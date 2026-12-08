# jarvis_contracts

Canonical observation, command, episode, capability, proposal, receipt and
host contracts. The host authenticates peers and resolves private paths;
Jarvis admits opaque IDs and bounded data. `Jarvis.Host.Activity` constructs
ordered canonical initial snapshots and heartbeats. `Jarvis.Host.Executor`
exposes the reviewed read-only project scan seam, not general execution.

These application contracts are not wire authentication or OS isolation.

The resource observation reports only enrolled project/resource identity and
revision on a current source binding. The optional reviewed resource read
callback returns bounded UTF-8 evidence; the host verifies access and version.
