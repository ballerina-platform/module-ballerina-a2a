# Ballerina A2A Module Examples

## Overview

Runnable examples demonstrating `ballerina/a2a`'s client and listeners --
this module ships the HTTP+JSON and JSON-RPC bindings at protocol v1.0, both
sides. The first two examples use HTTP+JSON.

### Call an Agent

Discovers a remote agent's Agent Card, connects, sends a message, and
handles both reply shapes (`a2a:Task` or a direct `a2a:Message`). Point it
at any A2A HTTP+JSON v1.0 agent; defaults to the official
[`dice_agent_rest`](https://github.com/a2aproject/a2a-samples/tree/main/samples/python/agents/dice_agent_rest)
sample from [`a2aproject/a2a-samples`](https://github.com/a2aproject/a2a-samples).
See [`call-an-agent/README.md`](call-an-agent/README.md).

### Serve an Agent

Serves an agent over A2A: an `a2a:AgentExecutor` holds the business
logic, a service declared as `service on new a2a:RestListener(...)`
carries the agent card and the
A2A operations, an `a2a:DefaultHandler` runs the task
lifecycle, streaming and push-notification config behind them, and an
`a2a:RestListener` serves it on the wire, card discovery included. Works
with `call-an-agent` pointed at its port, or any other A2A HTTP+JSON v1.0
client.
See [`serve-an-agent/README.md`](serve-an-agent/README.md).

### Serve over Both Bindings

Serves one agent over JSON-RPC and HTTP+JSON at once: an
`a2a:JsonRpcListener` and an `a2a:RestListener` share one `http:Listener`,
publish one card listing both interfaces, and hand every operation to one
`a2a:DefaultHandler`, so a task created over one binding is found over the
other.
See [`serve-over-both-bindings/README.md`](serve-over-both-bindings/README.md).
