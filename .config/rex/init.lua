-- Workspace.terminalOptionKeyBehavior = leftActsAsAlt のため option+; が ESC ; になり … が入力できない
rex.bind("alt+;", "com.superlogical.terminal.input", { parts = { { text = "…" } } })
