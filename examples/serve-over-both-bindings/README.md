# Ballerina A2A Module Examples: Serve over Both Bindings

## Overview

This example serves one agent over both A2A bindings at once: an
`a2a:JsonRpcListener` (JSON-RPC, at `/rpc`) and an `a2a:RestListener`
(HTTP+JSON, at `/rest`), both built on one `http:Listener`. Each service
declares its path, since a service declared without one is served at `/`, and
two at `/` on one `http:Listener` would clash. The two services
declare the same agent card and hand every operation to one
`a2a:DefaultHandler`, so the agent publishes a single card listing both
interfaces, and a task created over one binding is found over the other.

### Features

- **Two bindings, one port**: both listeners share an `http:Listener`, so the
  card at `/.well-known/agent-card.json` lists a JSON-RPC and an HTTP+JSON
  interface, in the order the services are attached (JSON-RPC first here,
  so a client that takes the first interface uses JSON-RPC).
- **One card**: a module-level `final readonly & a2a:AgentCard`, given to
  both services with `@a2a:ServiceConfig`.
- **One handler**: a module-level `a2a:DefaultHandler`, so the task state is
  shared across both bindings.
- **The same operations on both**: `remote` functions named for the JSON-RPC
  methods on one side, `resource` functions on the HTTP+JSON routes on the
  other. Push notifications are left out of both, so both advertise the same
  capabilities.

## Running the Example

Start the program using the Ballerina runtime:

```sh
bal run
```

```
Weather Agent listening on http://localhost:9090 (/rpc and /rest)
```

To run it on a different port:

```sh
bal run -- -ClistenerPort=9999
```

## Calling It

The card lists both interfaces:

```sh
curl -s http://localhost:9090/.well-known/agent-card.json
```

Send a message over JSON-RPC:

```sh
curl -s http://localhost:9090/rpc \
  -H 'Content-Type: application/json' -H 'A2A-Version: 1.0' \
  -d '{"jsonrpc": "2.0", "id": 1, "method": "SendMessage", "params": {"message": {"messageId": "m1", "role": "ROLE_USER", "parts": [{"text": "what is the forecast?"}]}}}'
```

Then read the same task over HTTP+JSON, using the task id from the reply:

```sh
curl -s http://localhost:9090/rest/tasks/<task id> -H 'A2A-Version: 1.0'
```

The [`call-an-agent`](../call-an-agent/README.md) example works against it
too, over HTTP+JSON.

## Code Structure

- **The listeners**: `final http:Listener shared = check new (listenerPort);`
  then `listener a2a:JsonRpcListener rpcListener = new (shared);` and
  `listener a2a:RestListener restListener = new (shared);`. Options such as
  `auth` and `publicUrl` must agree between the two, since they publish one
  card; set them on the first and the second takes them.
- **The services**: `isolated service /rpc on rpcListener` with `remote`
  functions, and `isolated service /rest on restListener` with `resource`
  functions, each annotated with `@a2a:ServiceConfig {agentCard: weatherCard}`.
- **The handler**: `final a2a:DefaultHandler handler`, built from the
  executor and used by both services.
