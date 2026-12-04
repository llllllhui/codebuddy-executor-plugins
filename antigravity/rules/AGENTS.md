# CodeBuddy Executor Policy

When the `codebuddy-executor` plugin is enabled, you may delegate self-contained coding, refactoring, debugging, test-writing, or codebase-analysis subtasks to the local `codebuddy` CLI (default model: `deepseek-v4.1-flash`, full-access mode).

- **Delegate when**: The user asks to use CodeBuddy, or a subtask has clear file boundaries, concrete acceptance criteria, and can be executed independently.
- **Keep in main agent**: High-level planning, architectural trade-offs, user clarifications, and final verification (`git diff` review and test confirmation).
- **How to invoke**: Always load the `codebuddy-executor` skill and run its wrapper script rather than calling raw `codebuddy -p --output-format json` directly (raw JSON output is large and bloats context).
- **Never trust blindly**: After CodeBuddy modifies files, inspect the diff and verify test results before reporting completion.
