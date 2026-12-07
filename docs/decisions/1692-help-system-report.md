# 1692: system report and help request client (#1743)

**Decision.** `SystemReport.current(client:extra:)` builds ordered entries, then a final pass drops any key outside
`^[a-z0-9_.]{1,48}$`, replaces the home directory with `~` and the user name with `<user>`, drops any value that is
still an absolute path, truncates values to 500 characters and stops at 64 entries. Built-in entries come first, so
a bad or crowded `extra` never displaces them.

`HelpRequestClient` reuses `HorizonRelayClient`'s transport (`postHelp`) and `HorizonRelay.baseURL()`. Status maps
429 → `.rateLimited`, 503 → `.disabled`, 400/413 → `.rejected(code)`, 0 → `.network`, anything else → `.server`.

The daemon answers relay failures in `SubmitHelpResponse.error_code` (`rate_limited|disabled|rejected:<code>|server|network`)
rather than as an RPC error, so the client shows its own message. Submit builds the report itself, from the same
inputs as `GetSystemReport`.

**Verification.** `SystemReportTests`, `HelpRequestClientTests`, `HelpRPCTests`; star-desktop `checkProtoSync compileKotlin`.
