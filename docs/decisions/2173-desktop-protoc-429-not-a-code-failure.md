# 2173 — Desktop unit tests red on ubuntu: a protoc 429, not code

Decision: close #2366 without a code change.

Evidence: run 48798194288, job 150029031390: `:generateProto` could not resolve `protoc-4.28.3-linux-x86_64.exe` (429 Too Many Requests from repo.maven.apache.org) on 4 of 4 attempts; the `Cache protoc` step missed. Run 48711338680 (develop@9f7364ab28) passed the same job.

Not done: restoring the protoc cache from develop onto new branches. It would be a workflow change, which the owner files, because MASON runs the base branch's workflows.
