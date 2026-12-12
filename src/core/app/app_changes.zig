//! The shapes of a person's permission-mode and model changes, which the
//! permission and model commands apply.

const types = @import("../shared/types.zig");

/// A permission mode change: from `old` to `target`. A reset (`/permissions reset`) goes to ask and
/// clears the session grants. `typed` is whether a person typed `/permissions`: that command prints a
/// notice when its change applies, and Shift+Tab prints none.
pub const PermissionModeChange = struct {
    old: types.PermissionMode,
    target: types.PermissionMode,
    reset: bool,
    typed: bool,
};

/// The effort and speed the model picker chose. They apply after the model changes.
pub const PickerChoice = struct {
    effort: types.ReasoningEffort,
    fast_mode: bool,
    ultrafast_mode: bool,
    /// The effort applies though the model lists no levels: the model list
    /// was not read (`PickedModel.effort_stands`).
    effort_stands: bool = false,
};

/// A model change from `from` to `to`. `announce` is whether a typed `/model` prints its announcement when the change
/// applies. `picker` holds the effort and speed the model picker chose; it is null for a typed change.
pub const ModelChange = struct {
    from: []const u8,
    to: []const u8,
    announce: bool,
    picker: ?PickerChoice,
};

/// The model a picker pick chose, with the speed it chose.
pub const PickedModel = struct {
    model: []const u8,
    fast_mode: bool,
    ultrafast_mode: bool,
    /// The model list was not read, so the pick's effort stands as typed
    /// though no levels are known (`model_capabilities.effortVerdict`).
    effort_stands: bool = false,
};
