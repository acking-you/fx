# libfx

libfx is the agent from [fx](https://github.com/vercel-labs/fx), the open source coding agent from Vercel Labs, as a JavaScript library. You give it a model, instructions and your own tools, and it runs the conversation: the model loop, streaming, tool calls, retries, steering and images. It's the same Zig engine that runs fx in a terminal, built as a Node.js addon and as WebAssembly.

The hard part of running an agent on a server is that the server goes away. A function reaches its time limit in the middle of a reply, a deploy replaces the process, or it crashes during a tool call. libfx stores every prompt before it accepts it and every step of a turn as the turn runs, so the next process that picks up the session continues the turn where it stopped. On Vercel, that takes one route and one line of `vercel.json`.

```sh
npm install libfx
```

```js
import { createFxAgent } from "libfx";

const agent = createFxAgent({
  model: "anthropic/claude-haiku-5.5",
  instructions: "Answer in one paragraph.",
});

const turn = agent.session().prompt("What is an agent loop?");

for await (const event of turn) {
  if (event.type === "text_delta") process.stdout.write(event.delta);
}

await agent.close();
```

Set `AI_GATEWAY_API_KEY` and run it with Node.js 20.19, 22.12, or newer. Model calls go through [AI Gateway](https://vercel.com/docs/ai-gateway), so any model it lists works, and on Vercel libfx uses the deployment's OIDC token instead of a key. libfx can also run on Google's Gemini API, on a user's own ChatGPT or Grok plan, or on another server through the OpenAI Chat Completions API. See [Providers](#providers).

Importing libfx and calling `createFxAgent()` touch no network, files or processes. The engine loads when a session runs its first turn.

The full documentation is at [fx.sh/docs/lib](https://fx.sh/docs/lib).

## How it fits together

| Object | What it is | How long it lives |
| --- | --- | --- |
| Agent | Configuration: model, instructions, tools, provider and where sessions live | As long as the server process |
| Session | One conversation | As long as its store keeps it |
| Turn | One prompt and everything the agent does to answer it | Until it ends with a stop reason |

An agent is configuration, and its conversations live in its sessions. Create each agent once per process with the same options on every server, and open a session for each conversation. Any process with that agent can run, continue or stream any of its sessions. An app can have [several agents](#several-agents), each with its own name.

Underneath the agent is `createFxEngine()`, a single conversation with no store, for when you don't want sessions. See [Without sessions](#without-sessions).

## Sessions

```js
const turn = agent.session().prompt("Plan the migration.");
const { sessionId } = await turn.accepted; // the prompt is stored

// Later, in any process that creates the same agent:
agent.session(sessionId).prompt("Start with the schema.");
```

- **One turn at a time.** A prompt sent while a turn runs waits behind it, even when it reaches a different server.
- **Turns finish on their own.** A turn runs to the end whether or not anyone reads its events, and a turn nobody reads holds no connection open: its view starts reading only once you use its events, `readable` or `result`. Stop it with `session.cancel()`, or with the `signal` you passed to `prompt()`.
- **Steering.** `session.steer(input)` steers the running turn the way the fx CLI does. While the model streams a reply, the steer cuts it short and the turn continues with it. While a tool runs, the steer waits for the tool. A steer sent while a turn waits to start joins that turn, and when no turn runs or waits, the steer becomes the next turn. A steer with images can't join a turn, so the running turn ends at its next safe point and the steer runs next. Its images are saved once with the session before the steer is sent, as a prompt's are, and a steer whose image can't be saved throws the store's error.
- **Retries are safe.** Give a prompt or a steer a `messageId`, and a repeated request with the same id runs nothing new. A repeated prompt follows the original turn, and its result has `repeated: true`. One id names one input, so a steer that reuses a prompt's id is rejected with `FX_MESSAGE_ID_IN_USE`. A steer's `user_message` event carries its id as `id` where it joined a turn.
- **Inputs have a size limit.** A prompt or steer whose input, with the session's `context` and settings, comes to more than 8 MiB of JSON is rejected with `FX_INPUT_TOO_LARGE` before anything is stored. The model can't take a larger one.
- **A refused prompt is never stored.** `prompt()` checks a prompt as the engine's `prompt()` does and throws a `TypeError` or `RangeError` for one libfx would refuse, such as an empty prompt, base64 that isn't canonical, an image whose bytes aren't its type, or more than 8 images. A prompt whose `signal` aborts before the prompt is stored isn't stored either, and its turn ends `cancelled`.

Each conversation can bring its own settings, which apply to the turns that session object starts:

```js
agent.session(sessionId, {
  model: { id: "anthropic/claude-opus-5.5", effort: "high" },
  instructions: "You review pull requests.",
  context: { userId }, // handed to every tool call
});
```

A turn's result says how it ended:

```js
const { stopReason, usage, error } = await turn.result;
```

`stopReason` is `end_turn`, `max_output_tokens`, `max_model_turns`, `refused` or `cancelled`. It's `error` when the turn failed, with the reason in `error`, and `unknown` when the process running it stopped before recording how it ended. A turn that stops at its step limit ends with `max_model_turns`. Earlier versions of libfx reported it as `refused`, so code that checks for `refused` to catch a step limit should check for `max_model_turns` too.

### Streaming to a browser

`turn.readable` is the turn as newline-delimited JSON, ready to return from a route. `session.stream(cursor)` returns every line after `cursor` and stays open for new ones, so a client that loses its connection reconnects to any server and carries on.

```js
// app/api/chat/route.js
import { agent } from "@/lib/agent";

export async function POST(request) {
  const sessionId = new URL(request.url).searchParams.get("sessionId") ?? undefined;
  // Check that the caller may use this session.
  const turn = agent.session(sessionId).prompt(await request.text());
  return new Response(turn.readable);
}

export async function GET(request) {
  const params = new URL(request.url).searchParams;
  const sessionId = params.get("sessionId");
  if (!sessionId) return new Response("sessionId is required", { status: 400 });
  // Same check as POST.
  return new Response(agent.session(sessionId).stream(Number(params.get("cursor") ?? 0)));
}
```

Each line is one JSON object with a `type`: the model's events, such as `text_delta` and `tool_start`, and the turn's own, `turn_start` (which carries the `sessionId`), `turn_end`, `turn_resume` and `turn_yield`. Lines from `session.stream()` carry a `cursor`. Store the last one you read and pass it back to resume after it. The `FxStreamLine` type lists every field.

## Durability

libfx stores a prompt before `turn.accepted` resolves, and stores each step of a turn while the turn runs. If the process running a turn dies, the next process that gets work for the session continues the turn from its last stored step. The model is told the turn was interrupted, so it can check what happened before going on.

A process that is about to stop can hand its turns off instead: `await agent.handOff()` stops each turn the process runs at its next safe point, the moment before a model request after the turn's first, sends new work to other processes, and resolves once the process has let go of its sessions. The next process continues each turn without telling the model, because nothing was interrupted. With `{ within }`, a turn that reaches no safe point in that many milliseconds is cut off as at a function's time limit; when several calls give a bound, the earliest cut-off holds. On `local()`, whose queue lives in its process, a handed-off turn continues at the session's next prompt or `resume()`. On Node.js, `createFxAgent()` hands off on `SIGTERM` by itself, as [On Vercel](#on-vercel) describes.

Where sessions live depends on where your code runs. libfx picks for you:

| Where | Durability | Sessions live in |
| --- | --- | --- |
| Vercel | `vercel()` | Vercel's [Workflow World](https://workflow-sdk.dev/worlds), the store and queue behind Vercel Workflow |
| Node.js | `local()` | Files in `FX_SESSIONS_DIR`, or in `libfx/sessions` under the system's temporary directory |
| Browsers | `memory()` | The page's memory |

To choose yourself, pass `durability`:

```js
import { createFxAgent, memory } from "libfx";
import { local } from "libfx/durable-local";

createFxAgent({ durability: local({ dir: ".fx/sessions" }) });
createFxAgent({ durability: memory() }); // nothing outlives the process
```

`local()` keeps each line of a session's stream in a file of its own. An open `session.stream()` reader checks all of them every 100 ms, and each prompt reads them once, so a session with tens of thousands of lines costs CPU while it sits idle and takes longer to accept a prompt. For long sessions, such as one session per chat in a chat app, keep sessions in a database-backed World with `world()`, as [Your own store](#your-own-store) describes.

On `local()`, `vercel()` and `world()`, a session id is a Workflow run id, `wrun_` followed by letters and digits. Take it from `turn.accepted` or `await agent.newSessionId()` instead of making one up. On `memory()`, any 1 to 128 letters, digits, `.`, `_` or `-` work.

The `maxDurationMs`, `pollMs` and `leaseMs` options take at most 2147483647 milliseconds, the longest a JavaScript timer waits, which is about 24.8 days. Earlier versions accepted a longer value, which now throws a `TypeError`. To run without a time limit, leave `maxDurationMs` out.

A session stores the conversation, and with each prompt and steer the caller's `context` and the session object's settings. Every process passes its own model, credentials, tools and skills when it creates the agent.

libfx doesn't know who is calling. Anyone with a session's id can prompt, steer, cancel, stream or checkpoint it, so your app must check that the caller may use a session before it opens it. A queue message only names an input libfx already stored: a delivery that names one the session's log doesn't hold runs nothing, and the agent's `onEvent` gets a `session.refused` event. If a session's saved checkpoint came from a different libfx version, tool set or model, the session still loads, and `onEvent` gets a `checkpoint.mismatch` event naming what changed.

### Several agents

An app can have more than one durable agent, each with its own model, instructions and tools. Give each one a name:

```js
export const support = createFxAgent({ name: "support", instructions: "Answer billing questions." });
export const coding = createFxAgent({ name: "coding", model: "anthropic/claude-opus-5.5", tools: codingTools });
```

A session belongs to the agent that created it, and its turns run only on an agent with that name. A prompt sent through another agent, such as `coding.session(supportSessionId).prompt()`, still runs on `support`, and the sending agent's `onEvent` gets a `session.forwarded` event. An agent created without a name is named `default`.

- Agents with the same name are copies of one agent, such as one on each server, and take turns running its sessions. In one process, every agent with a name on a store must have the same configuration: creating one with different options throws `FX_AGENT_NAME_IN_USE`. Agents created without a name or a durability share the name `default` and the default store, so an app that serves several customers gives each customer's agent its own name. Create an agent once, at module scope, or close it when you're done with it.
- Keep names stable. A session keeps the name it was created with, so renaming an agent leaves its sessions with no agent to run them.
- A process that gets a turn for a name it has no agent for refuses it with an `FX_NO_AGENT` error naming the agent, and the queue delivers it again.
- Agents share sessions through their durability. Give agents that share sessions the same durability, or none: agents created without one share the default.
- One route takes the deliveries for every World in the process and hands each to the agent of its name on the store it names. A World's store is its `store` option, or its name. An app that serves several customers gives each customer a store of its own, with `world()`'s `store`, and never shares one store between customers who must not reach each other's sessions.

### On Vercel

Add a route for libfx's queue deliveries:

```js
// app/api/libfx/route.js
import { wakeHandler } from "libfx";
import "@/lib/agents"; // creates the app's agents, so this function has them

export const POST = wakeHandler();
```

The route delivers each turn to the agent it belongs to, so one route serves every agent the module it imports creates. With one agent, `agent.wakeHandler()` does the same.

Then subscribe it to libfx's topic in `vercel.json`:

```json
{
  "functions": {
    "app/api/libfx/route.js": {
      "experimentalTriggers": [{ "type": "queue/v2beta", "topic": "__libfx_wkf_workflow_session", "retryAfterSeconds": 5 }]
    }
  }
}
```

The trigger makes the route private: it has no public URL, and only Vercel Queues can call it. Keep `wakeHandler()` on that route only. An app whose own World queues to a route the internet can reach must check that each request comes from its queue before it calls `wakeHandler()`. libfx runs only inputs its sessions already stored, but a forged request can still wake a session.

That's all. When no other invocation holds the session, `prompt()` runs the turn in the request that called it, so the first model request goes out without a queue hop, and the function stays alive for the turn after the route responds. Vercel Queues keeps the prompt until after that request's time limit, and if the request dies mid-turn, that delivery continues the turn. Other turns go through Vercel Queues to this route:

- When a turn gets within 30 seconds of the function's time limit, libfx stops it, and the next invocation continues it. `vercel({ reserveMs })` from `libfx/durable-vercel` changes that margin.
- When the function gets `SIGTERM`, as Vercel sends before it stops an instance, libfx hands the process's turns off with `agent.handOff({ within: 250 })`, and the next invocation continues them. Vercel gives a function 500 milliseconds after `SIGTERM`, so a turn that reaches no safe point in the first 250 is cut off, leaving time to store that. Then libfx raises `SIGTERM` again, so the process ends as it would have without libfx: Node.js exits by the signal when nothing else listens, and a `SIGTERM` listener of your app's own runs a second time. For a listener that must run once, set `handOffOnSigterm: false`, then call `await agent.handOff({ within })` from that listener and end the process there. A container or daemon gets a longer grace period, which `createFxAgent({ handOffOnSigterm: { within: 25_000 } })` puts to use.
- A function holds its session for as long as Vercel Queues keeps the turn's message for it, so nothing is written while a turn runs to show the function is alive. If the function's process exits mid-turn, Vercel runs the same delivery again about a second later, and that invocation continues the turn.
- A function that stops without its process exiting holds the message until the queue's hold on it runs out, up to five minutes. A prompt sent to the session meanwhile continues the turn at that function's time limit, if that comes sooner. `vercel({ leaseMs: 15_000 })` bounds that case: the function renews a 15-second lease on its session every 5 seconds, and the session frees about 15 seconds after the last renewal. With it, every prompt goes through the queue instead of running in the request.
- A function that only stalled and wakes up after that is refused at its next write, so two processes never write one session.

### Tools that change things

When a process dies during a tool call, libfx can't know whether the call finished. So each tool says whether it's safe to run twice:

```js
const byId = { type: "object", properties: { id: { type: "string" } }, required: ["id"] };

const tools = [
  {
    name: "get_order",
    description: "Look up an order.",
    inputSchema: byId,
    idempotent: true, // a lookup is harmless to repeat
    execute: ({ id }) => orders.get(id),
  },
  {
    name: "refund_order",
    description: "Refund an order.",
    inputSchema: byId,
    idempotent: true, // keyed on executionId, so running it again refunds once
    writes: true,
    execute: ({ id }, { executionId }) => payments.refund(id, { idempotencyKey: executionId }),
  },
];
```

When the turn continues, a call to an `idempotent: true` tool runs again. A call to any other tool never runs twice on its own: the model gets an error saying the call may have partly run, and decides whether to check, try again or ask the user. The turn's events end the call with that error too, as a `tool_end` with `isError: true`. libfx refuses a tool that doesn't set `idempotent`, so each one makes that choice. A call that finished before the process died keeps its result, whichever kind of tool it is: libfx stores each result as the call finishes.

Each call's `executionId` stays the same when it runs again. Pass it to the service your tool calls as an idempotency key, and a service that honors idempotency keys won't refund twice. That makes the tool safe to mark `idempotent: true` with `writes: true`.

A tool marked `idempotent: true` without `writes: true` starts as soon as the model asks for it, while libfx stores the call. If the process dies before the call is stored, the model asks again and the call gets a new `executionId`, which is harmless for a lookup. Every other tool starts only once its call is stored, so its `executionId` never changes.

### Your own store

`world()` from `libfx/durable-world` keeps sessions in a [Workflow World](https://workflow-sdk.dev/worlds) you create, such as Workflow's Postgres World:

```js
import { createWorld } from "@workflow/world-postgres";
import { createFxAgent } from "libfx";
import { world } from "libfx/durable-world";

const sessions = createWorld({
  connectionString: process.env.DATABASE_URL,
  namespace: "libfx",
  jobPrefix: "libfx_",
});
await sessions.start();

export const agent = createFxAgent({
  durability: world(sessions, { name: "postgres", queueDurable: true }),
});
```

A World that delivers queue messages over HTTP needs `agent.wakeHandler()`, or `wakeHandler()` for several agents, at the address it posts to. Workflow's Postgres World 5.0.2 posts every message to `/.well-known/workflow/v1/flow` on your app. `world()` takes options for what libfx can't learn from the World itself, such as how long a lease lasts and whether the queue keeps a message across crashes. The `WorldOptions` type documents each one.

On a World with Workflow's in-band writer fence, libfx writes each claim and record so that the World itself refuses a write from a worker another has replaced, and nothing of it is stored. libfx finds the fence in the World's capabilities, so there's nothing to configure. On a World without it, libfx detects the replaced worker after its write instead, and the session's log ignores what that worker wrote.

## Tools

```js
const agent = createFxAgent({
  tools: [{
    name: "get_order",
    description: "Look up an order by id.",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"] },
    idempotent: true,
    async execute({ id }, { signal }) {
      return orders.get(id, { signal });
    },
  }],
});
```

`execute` receives the model's input and a context:

| Field | What it is |
| --- | --- |
| `signal` | Aborts when the turn is cancelled |
| `executionId` | The call's id, the same if the call runs again after a crash |
| `sessionId` | The session the call belongs to |
| `context` | A copy of the JSON passed as `context` to `agent.session()`, taken when you call it |

Return a string to send it as is, or any other value to send it as JSON. A thrown error reaches the model as a failed tool result. To return images, return `{ type: "libfx.tool-result", text, images }`, with base64 image data.

When the model writes a number, integer, boolean, array, or object argument as JSON text, such as `"40"` for a field that `inputSchema` types as an integer, `execute` receives it as that type. Every other value arrives as the model wrote it.

Validate the input and authorize the action inside `execute`. libfx orders the calls but grants nothing itself.

On the native backend, calls to idempotent tools from one model response run at the same time, up to 16 at once. A tool that isn't idempotent runs alone, and so does one marked `writes: true`. Mark a tool `writes: false` to let it overlap with others anyway. On WebAssembly, calls run one after another.

`tools` can also be an object keyed by tool name. Add `{ name: "web_search", providerExecuted: true }` for AI Gateway's web search, which runs at the provider instead of in your code.

### Skills

```js
import { createSkillsAdapter } from "libfx/skills";
import { loadSkillFile } from "libfx/skills/node";

const skills = createSkillsAdapter([await loadSkillFile("./skills/review/SKILL.md")]);

const agent = createFxAgent({
  tools: skills.tools,
  instructions: skills.instructions,
});
```

`loadSkillFile()` reads one `SKILL.md` and nothing it references. A skill's tools set `idempotent` themselves.

libfx has no MCP support. To offer a remote server's tools, wrap each one as a host tool yourself.

## Models

```js
createFxAgent({ model: { id: "anthropic/claude-opus-5.5", effort: "high", fast: true } });
```

libfx reads a model id the way the fx CLI reads `FX_MODEL`: it trims the spaces around it, so `" anthropic/claude-opus-5.5 "` is that model, and an id of only spaces, such as `" "`, names no model, so AI Gateway uses fx's built-in one and a provider that needs a model refuses it. An empty string is refused. Earlier versions of libfx sent such an id as written.

`effort` and `fast` mean the same as the fx CLI's `--effort` and `--fast` flags. `ultrafast: true` asks for the faster, more expensive service tier on models that offer it. A setting the model doesn't support fails with an error whose `code` names it, such as `LIBFX_MODEL_UNSUPPORTED_EFFORT`.

`listModels({ apiKey })` returns the ids of AI Gateway's chat models: its language models, its routers, such as `vercel/auto`, and your team's virtual models, such as `vmc/<name>`. Behind a proxy that forwards only chat requests, pass the catalog yourself as `modelCatalog`, and the agent won't fetch it.

## Providers

### AI Gateway

AI Gateway is the default. libfx uses the first credential it finds: the `apiKey` option, then `AI_GATEWAY_API_KEY`, then on Vercel the deployment's OIDC token.

libfx asks AI Gateway to cache the start of each request, as the fx CLI does. Later requests in a session start with the same instructions, tools, and earlier messages, so models that support prompt caching read that part from the cache instead of processing it again.

### ChatGPT plans

An agent can run on a user's ChatGPT plan through Codex. Set `provider: "codex"` and give libfx the user's credentials:

```js
const agent = createFxAgent({
  provider: "codex",
  model: "gpt-6.1-sol",
  credentials: ({ provider, sessionId }) => tokens.load(provider, sessionId),
  onCredentials: (credentials, { provider, sessionId }) => tokens.save(provider, sessionId, credentials),
});
```

Name a model the plan serves, here or in `agent.session(id, { model })`. fx's default model is an AI Gateway id, so libfx refuses a Codex engine or session without one.

libfx calls `credentials()` in whichever process runs the turn. It refreshes the credentials shortly before they expire and once after a rejected request, then passes the new ones to `onCredentials` for you to save. Codex doesn't accept requests from web pages, so these turns run on your server.

To sign a user in, use `libfx/chatgpt`:

```js
import { startSignIn, finishSignIn } from "libfx/chatgpt";

// One request: send the user to signIn.url and keep signIn on the server.
const signIn = await startSignIn();

// A later request: the user pastes back the address OpenAI opened.
const credentials = await finishSignIn(signIn, pastedAddress);
```

After the user signs in, OpenAI opens a page at `localhost:1455` that doesn't load. That's expected: ask the user to copy the page's whole address and paste it back. If their account or ChatGPT workspace allows device code sign-in, `startDeviceSignIn()` returns a short code to enter on OpenAI's site instead, and `pollDeviceSignIn()` or `completeDeviceSignIn()` waits for it. Each step returns plain data, so a later request or function can finish it.

The sign-in uses the same OpenAI client as the Codex CLI, and the user's ChatGPT plan and OpenAI's terms apply to the turns.

### Grok plans

`provider: "grok"` runs on a user's Grok plan, with the same `credentials` and `onCredentials` callbacks, called with `provider: "grok"`. It needs a Grok model too, such as `model: "grok-4.7"`; the AI Gateway id `spacexai/grok-4.7` doesn't work on a Grok plan. libfx also checks that refreshed credentials still belong to the same xAI account. These turns run on your server too.

To sign a user in, use `libfx/grok`. Device code is the simplest:

```js
import { startDeviceSignIn, completeDeviceSignIn } from "libfx/grok";

// Show device.userCode and a link to device.verificationUrl.
const device = await startDeviceSignIn();

// Waits until the user enters the code. pollDeviceSignIn() checks once, for a later request.
const credentials = await completeDeviceSignIn(device);
```

`startSignIn()` and `finishSignIn()` work as for ChatGPT, except that xAI opens a page at `127.0.0.1`. The sign-in uses the same xAI client as the fx CLI, and the user's Grok plan and xAI's terms apply to the turns.

### Google Gemini

`provider: "google"` runs on Google's Gemini API with a Gemini API key:

```js
const agent = createFxAgent({
  provider: "google",
  model: "gemini-4-neon",
  credentials: async ({ provider, sessionId }) => ({ apiKey: await keys.load(provider, sessionId) }),
});
```

Name a Gemini model such as `gemini-4-neon`, `gemini-4-carbon`, `gemini-4-hydrogen`, or `gemini-3.5-flash-lite`, here or in `agent.session(id, { model })`. Requests go to `/v1beta/interactions` with `x-goog-api-key`. Keys aren't refreshed, so `onCredentials` and `refreshLock` don't apply. In libfx, only the Gemini API key route is supported; the Google AI Ultra plan sign-in is available in the fx CLI and TUI.

### Several servers, one account

The sessions in one process share each refresh. Across servers, two can notice the same expiring credentials at once, and the provider accepts only the first refresh. Pass `refreshLock` so they take turns:

```js
refreshLock: ({ provider, sessionId }, refresh) => locks.withLock(`${provider}:${accountOf(sessionId)}`, refresh),
```

libfx calls it with a function to run while you hold a lock on that user's account, for example in Redis. Inside it, libfx calls `credentials()` again and uses what another server already saved.

### Custom providers

An agent can run on a server that speaks the OpenAI Chat Completions API, such as a local model server or a router:

```js
const router = {
  name: "router",
  baseUrl: "https://openrouter.ai/api/v1",
  models: { "qwen/qwen3-coder": { contextWindow: 128000, supportsToolUse: true } },
};

const agent = createFxAgent({
  provider: router,
  model: "qwen/qwen3-coder",
  credentials: async ({ provider, sessionId }) => ({ apiKey: await keys.load(provider, sessionId) }),
});
```

Requests go to `{baseUrl}/chat/completions`, which must use HTTPS, or HTTP on `localhost`. Leave out `credentials` for a server that needs no key. `models` tells libfx what it can't ask the server: each model's context window and output limit, and whether it takes tools and images. A key isn't refreshed, so a rejected one ends the turn with the server's error. In a browser, the server must accept cross-origin requests, and the page can read the key.

Saved sessions follow the agent's provider: point an agent at another base URL and its sessions continue there, history included.

### Where credentials go

libfx adds Google, ChatGPT, Grok and custom-provider credentials to each request in JavaScript, just before it's sent, and sends them only to that provider. They never reach the engine. A request with credentials, AI Gateway's key or token included, doesn't follow a redirect, so the turn ends on it as an error; a `fetch` you pass must keep the request's `redirect: "manual"`. No credential is written to a saved session or passed to `onEvent`, and if a server quotes a key or token back in an error, libfx masks it before the error reaches the turn.

## Images

```js
agent.session().prompt([
  { type: "text", text: "What's wrong with this chart?" },
  { type: "image", mimeType: "image/png", data: base64Png },
]);
```

A session stores each prompt as JSON before it runs, so a session prompt takes image data as a base64 string. `createFxEngine()` also takes bytes, a `Blob` or a `File`. A session saves each image once, named by its SHA-256, before it stores the prompt, and the saved conversation refers to it by that name, so images don't count toward the 4 MiB the session's own checkpoints hold. Images a host tool returns are saved the same way; one that can't be saved stays in the tool's result, held inline. A session keeps its newest 4,096 images, up to 512 MiB of them; an older image leaves the conversation, and the model sees a note in its place. A checkpoint you take with `checkpoint()` carries the images' bytes, within its 4 MiB. An engine with a `persistence` store of its own keeps images inside its records and checkpoints, so they count toward that 4 MiB; for a conversation with many images, use a session with [durability](#durability). libfx never deletes a saved image; it lasts as long as the session's storage. Each prompt takes up to 8 PNG, JPEG, GIF or WebP images, at most 3.75 MiB each and 6 MiB together. Pass `resizeImage` to downscale or convert prompt images before they're sent.

## Diagnostics

`onEvent` receives diagnostics apart from the model's output: request timing and retries, and session events such as `session.deadline` when a turn stops for a function's time limit, and `session.handoff` when `handOff()` cuts one off at its bound. The `FxAgentEvent` type lists them all.

## Observe semantic execution

Pass `observe` to `createFxAgent()` or `createFxEngine()` to observe semantic execution on both native and Wasm backends. `hooks` is the old name of this option and still works; it is deprecated. Your host owns span topology, naming, redaction, and export. libfx doesn't load a tracing library.

```ts
import { createFxAgent, type FxHookEvent } from "libfx";

const observed: FxHookEvent[] = [];
const agent = createFxAgent({
  observe: {
    captureContent: true,
    onEvent(event) { observed.push(event); },
    onError(error) { console.error("Instrumentation callback failed", error); },
  },
});
```

`FxHookEvent` includes turn and step boundaries, model requests and completions, provider admission and first output, tool execution and accepted results, permission evaluation, and journal restore/commit/error receipts. Events carry the session ID, logical turn ID, and a fresh execution ID for each prompt or resume. Model-call and step ordinals are scoped to that execution; tool call IDs come from the model and survive recovery. Join a tool to its issuing model through `model.end.data.toolCalls`, without matching tool names or parsing UI events.

`tool.end` reports execution; `tool.result` means the result entered the conversation, not that storage accepted it. With content capture on, a `tool.end` output is the tool's own, and a `tool.result` output is the text the model received, which can end with a paragraph fx added after it: a notice that the same call failed before, or, on an `fx acp` session with code mode, a hint that starts with `Code mode:`. `journal.commit` follows a successful append and includes its validated cursor and sequence range. Journal receipts are session-scoped, with null turn and execution IDs. A yielded or paused turn stays resumable; `turn.end.data.handoff` identifies an explicit host handoff. Replaying saved results doesn't emit fresh tool execution events; an authorized rerun emits `tool.start` with `rerun: true` and the original call ID.

`wait.start` and `wait.end` describe actual input requests separately from permission evaluation. Their `kind` is `approval` or `question`; request IDs pair outcomes, including denial, cancellation, and failure. Native delegation events carry the child session and durable work ID. fx emits them for work the subagent tool starts, and a session made by `createFxAgent()` or `createFxEngine()` is not offered that tool, so it emits none. They occur on `fx acp` sessions where the client sets `_meta.fx.hooks` on `session/new`, `session/load`, or `session/resume`. On those sessions, child events retain that work ID, their own session/turn/execution identity, and the root and parent session IDs, so the host can join them even if delivery interleaves.

Host tools receive `context.observation` when observe is enabled. Wrap host-owned approvals or questions with `observation.wait(request, effect)`; the effect still owns the decision, response, cancellation, and error. For a host-created child engine, pass `observe: context.observation.childObserve()` to retain the parent tool relationship. These helpers are optional, and neither requires a tracing library. Native review, vision, title, and compaction calls use the model event family with an explicit purpose; tool-owned model calls include `parentCallId`.

Always call the host effect when `context.observation` is absent too. Turning observe off must not skip an approval or question; the observer doesn't make permission decisions.

JavaScript host-tool callbacks apply to the engine's own root session, not native descendant sessions. Descendant observation metadata doesn't authorize a cross-session host-tool request. A host-created child engine has its own root session and can pass `childObserve()` as its `observe` option for lineage.

Content capture defaults to off. Enabling it includes bounded messages, instructions, tool arguments/results, input prompts/answers, and schemas, which can contain sensitive application content. Each event has a shared 64 KiB text budget. For model requests, the newest messages are kept first from the last 128 messages, followed by instructions, tool descriptions, and schemas. Collections keep at most 128 entries, and tool `inputSchemaJson` fields keep at most 8 KiB each. `contentTruncated` marks omissions. JSON text fields can be prefixes after truncation; `inputSchemaJson` is complete JSON or null. Credentials, request headers, raw image bytes, and opaque provider replay state aren't fields in this protocol. Apply your own redaction before export.

Callbacks run in delivery order, but libfx doesn't await their promises. Callback throws and rejections go to `observe.onError` and don't fail or retry agent work. A slow synchronous callback still delays delivery, so enqueue events and let the host own buffering and flushing. Observations are best-effort, not a durable trace outbox or exactly-once delivery contract. Existing `onEvent` diagnostics and turn UI streams remain separate.

Auxiliary title-model calls can outlive `turn.end` and report model events with the same turn/execution IDs afterward. Their model-call IDs and `purpose: "title"` distinguish them from the finished agent loop.

## Without sessions

`createFxEngine()` is the engine under the agent: one conversation in the memory of one process, with no queue and no session store. Use it for a single request, a subagent inside a tool call, or a conversation you store yourself.

```js
import { createFxEngine } from "libfx";

const engine = await createFxEngine({ apiKey: process.env.AI_GATEWAY_API_KEY, model: "anthropic/claude-haiku-5.5" });

const turn = engine.prompt("Summarize this file.");
for await (const event of turn) {
  if (event.type === "text_delta") process.stdout.write(event.delta);
}

const checkpoint = await engine.checkpoint(); // opaque bytes, up to 4 MiB
await engine.close();

const restored = await createFxEngine({ apiKey: process.env.AI_GATEWAY_API_KEY, model: "anthropic/claude-haiku-5.5", checkpoint });
```

An engine differs from a session:

- On AI Gateway, it needs an `apiKey`.
- One prompt runs at a time, and breaking out of a turn's events cancels the turn.
- The turn itself has `cancel()` and `steer()`. Like a session's steer, it cuts a streaming reply short and waits for a running tool, and it takes text only.

To have the engine record the conversation as it runs, pass a `persistence` store instead of a checkpoint. A new engine on the same store can then `resume()` a turn the last process left open. A store needs two methods and can add a third, and the bytes are opaque, so it never has to understand them:

```ts
interface Persistence {
  load(): Promise<{
    checkpoint?: { data: Uint8Array; through: string };
    journal?: Iterable<JournalRecord> | AsyncIterable<JournalRecord>;
    head?: string | null;
  }>;
  append(input: { expected: string | null; idempotencyKey: string; data: Uint8Array; barrier: boolean; marks?: object[] }): Promise<{ cursor: string }>;
  saveCheckpoint?(input: { through: string; data: Uint8Array }): Promise<void>;
  marks?: boolean;
}

interface JournalRecord {
  cursor: string;
  data: Uint8Array;
}
```

Reject an `append()` whose `expected` isn't the last stored cursor with `FxFencedError`, so two processes can't write the same conversation. If your store keeps entries of its own after the last record, return the cursor the next `append()` should name as `head`. When a resumed turn left a tool call running, `resume({ onAmbiguous })` lets you return `"rerun"` to run it again under the same `executionId`. A resumed turn first sends, as `text_delta`, the reply the last process had started, since the new engine's host saw none of it. If that process stopped after the turn's final reply was stored but before the turn's end was, `resume()` then ends the turn with that reply instead of asking the model again.

The engine sends one `append()` at a time, and everything that happens while one is in flight goes in the next record. `barrier` is `true` when something waits for the record, such as a tool call with effects, or a turn's `result`, which resolves only once the record that ends the turn is stored and rejects if that record can't be stored. A store may acknowledge a record with `barrier: false` before it is durable, as long as it keeps records in order and acknowledges a barrier only once it and every record before it are durable. Set `marks: true` to receive each record's `marks`, which say where turns start (`{ start: turnId }`), yield and end, and which inputs a turn took (`{ accepted: id }`), so a store can track turns without reading records.

`prompt()` and `resume()` take `yieldAt`, a time in milliseconds since the epoch: the turn stops before its next model request after that time, with the stop reason `yielded`, and the next `resume()` continues it without telling the model it was interrupted. `turn.yield()` stops a running turn the same way at any time: at its next safe point, before a model request after the turn's first, with the stop reason `yielded`. It needs `persistence`.

When a turn has crashed the engine three times, `resume()` does not continue it: fx sends no model request and runs no tool again, the stream sends fx's notice as text, the stream and `result` reject with an error whose `code` is `"crash_loop"`, and a later `resume()` returns `null`. In a durable session, the turn ends with a `turn_end` whose `stopReason` is `"error"` and whose `error.code` is `"crash_loop"`. Each resume counts the crash it resumes from. A yield, a durable hand-off, and a deadline cut-off are not crashes, but a process that dies during the turn, such as on an unhandled SIGTERM, is.

A turn's `cancel()` goes into the journal ahead of the turn's end: on the native backend as soon as it is called, and on WebAssembly when the turn next sees it, such as when the tool call it waits for comes back. The turn's `result` says `cancelled` only once the turn's records are stored. A cancel that comes after the turn yielded ends the turn first; when fx cannot end it then, as when the core stops, the result says `yielded`, and the turn stays open as any yielded turn does. If the process stops after the cancel is stored and before the turn's end is, `resume()`, or `prompt()` with that turn's `turnId`, ends the turn as `cancelled`: it sends no model request, runs no tool call again, and asks `onAmbiguous` about none. A new `prompt()` ends that turn as cancelled too. In a durable session, a worker that finds a cancel of the open turn in the session's log ends the turn the same way.

A journal or `checkpoint` from a newer libfx fails with `FxJournalVersionError`. So does a journal that holds a cancel, when an older libfx loads it. `createMemoryPersistence()` is a reference store for tests.

## Runtimes

| Runtime | Backend |
| --- | --- |
| Node.js 20.19, 22.12, or newer on macOS or Linux, x64 or arm64 | Native addon. Linux needs glibc 2.34 or newer. |
| Node.js elsewhere | WebAssembly with JSPI. Some Node versions need `--experimental-wasm-jspi`. |
| Browsers | WebAssembly with JSPI, from `libfx/browser` |
| Bun | The same as Node.js. For WebAssembly, use Bun 1.4.2 or newer. |

The default `backend: "auto"` tries the native addon first. Pass `"native"` or `"wasm"` to require one, and call `getBackendInfo()` to see what would load without creating anything.

Each platform's addon is its own package, such as `@libfx/libfx-linux-x64-gnu`, and npm installs only the one for your machine as an optional dependency of libfx. When it is missing, for example because optional dependencies were omitted or the lockfile came from another platform, `getBackendInfo()` names the package and `"auto"` uses WebAssembly instead. Node.js loads the WebAssembly backend only for that fallback.

Next.js works in Node.js route handlers, with webpack or Turbopack, and doesn't need `serverExternalPackages`. CommonJS apps can `require("libfx")`. With TypeScript's `moduleResolution: "bundler"`, add `"node"` to `customConditions` to get the Node.js types.

In a browser build, `createFxAgent` and `createFxEngine` load `fx-core.wasm`, and `createFxTerminal` loads `fx-term.wasm`. Importing `libfx/browser` does no work, so a client component that a server renders can import it. Next.js copies only the files an app's client code uses into the build. Vite 8 copies both unless you set `build.rolldownOptions.experimental.lazyBarrel` to `true`, though a browser still downloads only the file the app uses. esbuild copies neither, so serve the file yourself and pass its URL as `wasm`.

If a CDN serves the `.wasm` files, for example through Next.js's `assetPrefix`, it must send `Content-Type: application/wasm` so the browser can compile while it downloads. Otherwise libfx downloads the whole file before compiling it. When the files come from a different origin than the page, the response also needs CORS headers, such as `Access-Control-Allow-Origin`, or the browser blocks the request.

### The embedded C runtime

This fork also embeds fx in a native program through the C ABI in `include/fx.h`. `fx_runtime_create` takes a JSON config with `home`, `workspace_root`, an optional `api_key` and `responses_base_url`, and `environment` entries, and each runtime keeps two environments without changing the host process's own:

- fx reads its own values first: `HOME` set to `home`, so settings, sessions, and credentials live under `<home>/.fx`, `api_key` as `OPENAI_API_KEY`, `responses_base_url` as `FX_RESPONSES_BASE_URL`, every `environment` entry, and the host's provider variables when `inherit_provider_environment` is true.
- A program the runtime starts, such as a shell command, inherits the host's environment as it was at create, without the names that have a provider prefix (`FX_`, `OPENAI_`, `GROK_`, `CODEX_`, `AI_GATEWAY_`, `VERCEL_`, `GEMINI_`, `GOOGLE_`, `XAI_`, `OPENROUTER_`), plus the `environment` entries without such a prefix. It keeps the host's `HOME`, so `git`, `rustup`, and other tools find the user's configuration, and it never gets the runtime's key or base URL. A `~` in a file tool's path and the home directory the model is told follow the same `HOME`.

An `environment` entry replaces the host's value for fx and its programs, so an entry with an empty value hides a host variable, such as the variable an application reads its own key from. Give a key that only fx should read a name with a provider prefix, such as `FX_`.

`responses_base_url` must use `https`, or `http` only for `localhost`, `127.0.0.1`, or `[::1]`, with no user, query, or fragment. `fx_runtime_create` refuses any other with `FX_ERROR`, and `fx_last_error` names the error and the rule, such as `InsecureBaseUrl: base_url uses https, or http only for localhost, 127.0.0.1, or [::1]`. An `FX_RESPONSES_BASE_URL` or `OPENAI_BASE_URL` in `environment` is not checked at create; when it names a URL fx will not use, the `gateway` connection gets no key and sends no request, and no other URL stands in for it.

`retry_budget_ms` bounds how long fx resends a model request after a failure that is not the request's fault: no connection, a connection or stream that breaks, a rate limit (HTTP 429 that names no spent quota), or an HTTP 5xx other than 501 and 505. It counts in milliseconds from the request's first such failure and holds for every request of a session's turns and of their subagents. fx starts no resend after it, and the request ends on its error: after an HTTP error status the turn ends with stop reason `refusal` and the error as the agent's message, and after a connection or stream failure, or a provider error inside the stream, `session/prompt` answers with a JSON-RPC error. Left out, the budget is five minutes, as for `fx ask`, and 0 ends a request at its first such failure. `fx_runtime_create` refuses a budget longer than a day, and `fx_last_error` reads `InvalidRetryBudget: retry_budget_ms is at most 86400000, one day in milliseconds`. Failures that a resend cannot fix, such as HTTP 400 or a refused sign-in, end the turn at once whatever the budget, and the safety review of a command keeps its own bound of two minutes. Up to fx 0.0.24 an embedded runtime had no budget and resent such a request until the host cancelled the turn, and those versions refuse the field at create. A host that relied on the wait sets a longer budget, up to a day, and cancels the turn when it wants to stop.

Without `XDG_CACHE_HOME`, the `fxtool` helper that commands use to call the agent's tools lives in the host user's cache folder (`~/Library/Caches/fx` on macOS, `~/.cache/fx` on Linux), which every runtime in the process and the fx CLI share.

In the `auto` permission mode an embedded runtime sends every `exec_command` call to the safety review, a model request on the runtime's own connection, before the command runs. The fx CLI lets a routine command such as `git status` skip that review after a check that runs a second copy of the fx program. A library has no such copy, and fx never starts the host program in its place. Up to fx 0.0.23 that check started the host program a second time and failed, so those commands were reviewed there as well.

On the `gateway` connection the review asks the runtime's endpoint for the model that the `review_model` setting names, in `<home>/.fx/settings.json` or as an `environment` entry `FX_REVIEW_MODEL`, so a host can give one runtime a faster model of the same endpoint for its reviews. Without one, the session's model reviews. The endpoint must serve that model: a review it refuses, as with HTTP 404, is not sent again and no other model reviews in its place, so the command runs only if the client's permission request allows it. Up to fx 0.0.24 that review always asked for the session's model.

Up to fx 0.0.23, a program got `HOME` set to the runtime's `home`, the runtime's key and base URL, `FX_EMBEDDED_RUNTIME`, every `environment` entry, and with `inherit_provider_environment` the host's provider variables, and `fxtool` lived under `home`. To give programs the runtime's `home` again, add `{"key": "HOME", "value": "<home>"}` to `environment`. A base URL fx would not use was passed over for `https://api.openai.com/v1`, which then got the key; now create fails, so point `responses_base_url` at a URL that meets the rule above.

## The fx terminal in a browser

```js
import { createFxTerminal, xtermAdapter } from "libfx/browser";

const terminal = await createFxTerminal({
  terminal: xtermAdapter(term), // an xterm.js Terminal
  env: { AI_GATEWAY_API_KEY: shortLivedKey },
});

await terminal.interactive;
```

This is the fx CLI's interface compiled to WebAssembly. Your page supplies storage for its sessions, settings and sign-in, and can give it a workspace that runs commands. See [Terminal](https://fx.sh/docs/lib/terminal).

The terminal's sign-in, model and usage requests carry a credential or a sign-in code, so none follows a redirect: fx takes a redirect as a refused or failed request. A `fetch` you pass must keep each request's `redirect: "manual"`.

## Entry points

| Import | What's in it |
| --- | --- |
| `libfx` | `createFxAgent`, `createFxEngine`, `createFxTerminal`, `memory`, `listModels`, `createMemoryPersistence`, `FxFencedError`, `FxJournalVersionError`, `supportsJspi`, `xtermAdapter`, `encodeXtermKeyEvent`, and on Node.js `getBackendInfo` and `wakeHandler` |
| `libfx/node`, `libfx/browser` | The same, for Node.js or browsers explicitly |
| `libfx/wasm` | The WebAssembly SDK without packaged asset paths, so you pass `wasm` yourself |
| `libfx/durable-local`, `libfx/durable-vercel`, `libfx/durable-world` | `local()`, `vercel()` and `world()` |
| `libfx/chatgpt`, `libfx/grok` | Sign-in for ChatGPT and Grok plans, and `refreshCredentials` |
| `libfx/skills`, `libfx/skills/node` | `createSkillsAdapter`, and `loadSkillFile` for Node.js and Bun |

Every entry point ships TypeScript types, and the package has no runtime dependencies.

## For coding agents

- **Docs as Markdown:** [fx.sh/llms.txt](https://fx.sh/llms.txt) indexes every page, and each page has a `.md` version, such as `https://fx.sh/docs/lib/durability.md`. The declarations in `types/` are the exact API.
- **Agents at module scope:** create each agent once at module scope, not per request, and open `agent.session(id)` for each conversation.
- **Session ids:** take them from `turn.accepted` or `agent.newSessionId()`. On every durability except `memory()`, an id that isn't a Workflow run id throws.
- **Side effects:** every tool sets `idempotent`. Set it to `true` only on tools that are safe to run twice, and pass `executionId` to services that take an idempotency key.
- **Deployments:** on Vercel, the `wakeHandler()` route and its `vercel.json` trigger are both required, or prompts are stored and never run. The route must import the module that creates the agents.
- **Several agents:** give each durable agent its own `name`, and never rename one that has sessions.
- **Credentials:** keep keys and ChatGPT or Grok credentials on the server, and the object `startSignIn()` returns too.
- **Checking a setup:** `getBackendInfo()` reports which backend would load without creating anything or making requests.
- **Changing libfx:** the source is in the [fx repository](https://github.com/vercel-labs/fx) under `sdk/`. Its `AGENTS.md` files name the tests each change needs.

## Upgrading from 0.0.13

In libfx 0.0.13 and earlier, `createFxAgent()` created the engine. It now creates the durable agent, so rename those calls to `createFxEngine()`. Old code runs against the agent once its tools set `idempotent`, with a few differences: breaking out of a turn's events no longer cancels it, turns have no `cancel()` or `steer()` (the session does), and `persistence` and `sessionId` throw because the durability holds the session.

`libfxApiVersion` is now 3. Every tool given to `createFxAgent()` must set `idempotent`, and a tool's `writes` now defaults to the opposite of `idempotent`, in the engine too, so a tool that isn't marked idempotent runs alone. A journal written by this libfx can't be loaded by an older one, which fails with `FxJournalVersionError`.

## Security

Your tools and skill loaders have whatever access your code gives them. libfx orders their calls but grants nothing itself, and the native backend doesn't turn on fx's built-in shell or file tools. Don't put long-lived keys in browser code, and treat the `nativeAddon` and `gatewayChatUrl` options as trusted configuration.

## Contributing

libfx is developed in the [fx repository](https://github.com/vercel-labs/fx), under `sdk/`. Bug reports and pull requests are welcome. See [CONTRIBUTING.md](https://github.com/vercel-labs/fx/blob/main/CONTRIBUTING.md) to get started.

## License

[Apache-2.0](https://github.com/vercel-labs/fx/blob/main/LICENSE)
