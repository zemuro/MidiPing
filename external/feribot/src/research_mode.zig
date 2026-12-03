// SPDX-License-Identifier: MIT
// Only the dedicated executable opts in. Identity probe/Core retain their gates.
const root = @import("root");
pub const native = @hasDecl(root, "feribot_native_research") and root.feribot_native_research;
pub const enabled = @import("builtin").is_test or native;
