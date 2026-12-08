## Overview

This module provides a Ballerina client and server for the [Agent2Agent (A2A) protocol](https://a2a-protocol.org/latest/specification/) v1.0, an open protocol for communication between independent AI agents.

A2A lets an agent discover what another agent can do, delegate work to it, and follow that work as it progresses. An agent publishes an Agent Card describing its skills, transports, and authentication requirements; a client reads that card and talks to the agent over the transport it declares.

It includes capabilities for:

1. **Connecting to an agent** – Discover an agent from its Agent Card and open a client against the transport it declares.
2. **Delegating work** – Send a message and receive either a direct reply or a long-running task to follow.
3. **Following progress** – Stream updates as they happen, or register a webhook and be called back.
4. **Authenticating** – Satisfy the security schemes an agent declares, per skill where they differ.
5. **Serving an agent** – Write the agent's logic as one `execute` method and publish it as an A2A agent, with the task lifecycle, streaming, and discovery handled for you.

The specification defines three transport bindings. The client speaks **HTTP+JSON** and **JSON-RPC**, and `a2a:Client` picks the one an agent's card offers; a card offering only gRPC is rejected when the client is constructed, rather than at the first call. The server implements **HTTP+JSON** (`a2a:RestListener`) and **JSON-RPC** (`a2a:JsonRpcListener`).

## 1. Connecting to an agent

`Client` is the type to reach for. Give it an agent's base URL and it fetches the Agent Card from the well-known endpoint, picks the binding the card offers (JSON-RPC or HTTP+JSON), and connects. Every operation below behaves the same whichever binding was chosen, and a failure is the same `a2a:Error` subtype.

```ballerina
import ballerina/a2a;

final a2a:Client agent = check new ("https://agent.example.com");
```

Construction is where a mismatch surfaces: an unreachable agent, a card that does not parse, or a card offering no binding this module speaks all fail here rather than on the first operation.

A `Client` is cheap to construct and needs no teardown — there is deliberately no `close`. Prefer one long-lived client per agent over one per request.

`Client` takes the first interface in the card's `supportedInterfaces` that is JSON-RPC or HTTP+JSON and declares A2A v1.0 or no version; the specification lists the preferred interface first. `getBinding()` tells which was chosen:

```ballerina
final a2a:Client agent = check new ("https://agent.example.com");
if agent.getBinding() == a2a:JSONRPC {
    // or a2a:HTTP_JSON
}
```

`a2a:JsonRpcClient` and `a2a:RestClient` speak one binding each. Reach for them to insist on a binding, for example to test an agent's JSON-RPC interface specifically; they take the same arguments and have the same operations.

### 1.1 Connecting from an already-resolved card

When you have already fetched the card — to inspect its skills before deciding to call it — hand it over directly and it is not fetched twice:

```ballerina
a2a:AgentCard card = check a2a:resolveAgentCard("https://agent.example.com");
final a2a:Client agent = check new (card);
```

## 2. Delegating work

Every operation takes a single request record, matching the specification's own request messages. Optional fields are omitted rather than passed as nil.

`sendMessage` returns either a `Task` — work the agent has accepted and will continue — or a `Message`, a direct conversational reply with no task behind it:

```ballerina
public function main() returns error? {
    a2a:Task|a2a:Message reply = check agent->sendMessage({
        message: {
            messageId: "msg-1",
            role: a2a:ROLE_USER,
            parts: [{text: "What is the weather in Colombo?"}]
        }
    });

    if reply is a2a:Task {
        io:println("task ", reply.id, " is ", reply.status.state);
    } else if reply is a2a:Message {
        io:println("direct reply: ", reply.parts);
    }
}
```

> **Note:** Match each arm explicitly rather than relying on `else` to narrow. Every specification type in this module is an open record, so `else` after `is a2a:Task` leaves the value typed as the full union — the compiler will reject a field access there.

### 2.1 Message parts

A `Message` carries one or more parts. Exactly one of `text`, `raw`, `url`, or `data` is set on each — the variant is determined by which field is present, not by a discriminator field:

```ballerina
a2a:Message msg = {
    messageId: "msg-2",
    role: a2a:ROLE_USER,
    parts: [
        {text: "Summarize this report."},
        {raw: check io:fileReadBytes("report.pdf"), mediaType: "application/pdf"}
    ]
};
```

`raw` is `byte[]` in Ballerina and base64 on the wire; the conversion happens for you in both directions.

### 2.2 Following a task

`getTask` retrieves a task's current state. `historyLength` bounds how much conversation history comes back with it:

```ballerina
a2a:Task task = check agent->getTask({id: "task-1", historyLength: 10});
```

`cancelTask` asks the agent to stop. An agent that has already finished, or that does not allow cancellation, answers with `TaskNotCancelableError`:

```ballerina
a2a:Task canceled = check agent->cancelTask({id: "task-1"});
```

`listTasks` pages through tasks with a cursor. Every filter field is optional:

```ballerina
a2a:ListTasksResponse page = check agent->listTasks({
    status: a2a:TASK_STATE_WORKING,
    pageSize: 20
});

while page.nextPageToken != "" {
    page = check agent->listTasks({pageSize: 20, pageToken: page.nextPageToken});
}
```

## 3. Following progress

### 3.1 Streaming

`sendStreamingMessage` and `subscribeToTask` return a `stream<StreamResponse, error?>`. Each event is a `Task`, a `Message`, a `TaskStatusUpdateEvent`, or a `TaskArtifactUpdateEvent`. The stream closes on a terminal task state:

```ballerina
stream<a2a:StreamResponse, error?> events =
    check agent->sendStreamingMessage({message: msg});

check from a2a:StreamResponse event in events
    do {
        if event is a2a:TaskStatusUpdateEvent {
            io:println("state: ", event.status.state);
        } else if event is a2a:TaskArtifactUpdateEvent {
            io:println("artifact: ", event.artifact.artifactId);
        }
    };
```

`subscribeToTask` attaches to a task that is already running:

```ballerina
stream<a2a:StreamResponse, error?> events = check agent->subscribeToTask({id: "task-1"});
```

Pass `maxReconnectAttempts` to have a dropped connection resubscribe automatically:

```ballerina
final a2a:Client agent = check new ("https://agent.example.com", maxReconnectAttempts = 3);
```

A dropped connection is a failure reading it before the agent ends the stream, such as the read timing out (`clientConfig.timeout`) or the connection being reset. A stream the server ends cleanly is over, even without a final status, and is not resubscribed. An error the agent sends ends the stream without a reconnect, whether it is an A2A error or a plain `event: error` frame from the agent's server, and reaches the caller as an `a2a:Error`. Reconnecting there could let a successful resubscription hide the failure.

Per specification section 3.1.6 a resubscription replays the task's current state, so no event is lost across a reconnect — only possibly repeated. Callers already have to tolerate duplicate and out-of-order status updates, so this adds no new burden.

When the Agent Card says the agent does not support streaming, `sendStreamingMessage` degrades to a single unary call wrapped as a one-event stream instead of opening a connection the server would reject. `subscribeToTask` has no unary equivalent, so it fails with `UnsupportedOperationError`.

### 3.2 Push notifications

Rather than holding a stream open, register a webhook and let the agent call you back:

```ballerina
a2a:TaskPushNotificationConfig config = check agent->createTaskPushNotificationConfig({
    taskId: "task-1",
    url: "https://client.example.com/webhooks/a2a"
});
```

The server assigns the config an `id`, which is what the other three operations address it by. It is optional on the record, since a caller does not supply one when creating:

```ballerina
a2a:ListTaskPushNotificationConfigsResponse configs =
    check agent->listTaskPushNotificationConfigs({taskId: "task-1"});

string? configId = config?.id;
if configId is string {
    check agent->deleteTaskPushNotificationConfig({taskId: "task-1", id: configId});
}
```

Deletion is idempotent per specification section 3.1.10.

## 4. Authenticating

### 4.1 Standard transport authentication

OAuth2, JWT, mutual TLS, and HTTP basic or bearer are configured through `clientConfig`, which is a standard `http:ClientConfiguration`. Token exchange and refresh are handled by `ballerina/oauth2` and `ballerina/jwt` as usual:

```ballerina
final a2a:Client agent = check new ("https://agent.example.com", clientConfig = {
    auth: {
        tokenUrl: "https://auth.example.com/oauth2/token",
        clientId: "...",
        clientSecret: "..."
    }
});
```

`ballerina/oauth2` fetches the first token while the client is being built, so a wrong client secret or an unreachable token endpoint surfaces from `new a2a:Client(...)` (and from `a2a:resolveAgentCard`) as an `a2a:InternalError` whose message names the agent and carries the token endpoint's response. It is a returned error, not a panic. A token that cannot be refreshed later fails the call that needed it.

### 4.2 Credentials by security-scheme name

An agent can declare several schemes, and a client may hold a different credential for each — two bearer tokens on one agent, say, which a single `headers` map cannot express. For schemes that reduce to one header value, supply a `CredentialProvider`. It is consulted per request and keyed by the scheme name the Agent Card uses:

```ballerina
final a2a:InMemoryCredentialStore store = new ({
    "staffAuth": "eyJhbGciOi...",
    "apiKeyAuth": "sk-..."
});

final a2a:Client agent = check new ("https://agent.example.com", credentials = store);
```

An agent built with this package's listener and `auth` publishes its schemes for you, named `bearerAuth` for JWT and OAuth2 entries and `basicAuth` for Basic ones ([section 7.7](#77-authenticating-callers)), so `new a2a:InMemoryCredentialStore({"bearerAuth": token})` is all such an agent needs.

Implement `CredentialProvider` yourself to source credentials from wherever they actually live — a vault, a config file, a per-session store. Returning `()` is normal and not an error: the request is sent without that credential and the agent decides how to respond.

### 4.3 Skill-level requirements

A skill can require more than the agent as a whole does. `AgentSkill.securityRequirements` carries what a given skill asks for, and an empty list means it inherits the card's:

```ballerina
foreach a2a:AgentSkill skill in card.skills {
    if skill.id == "adjust-payroll" {
        io:println(skill.securityRequirements);
    }
}
```

When an agent needs authorization it cannot obtain itself, it parks the task in `TASK_STATE_AUTH_REQUIRED` and attaches a status message explaining what it needs (specification section 7.6):

```ballerina
if task.status.state == a2a:TASK_STATE_AUTH_REQUIRED {
    a2a:Message? prompt = task.status?.message;
    // surface the prompt to whoever can satisfy it, then resume
}
```

### 4.4 When the agent rejects the credentials

A rejected request has two distinct causes, and each has its own error type:

```ballerina
a2a:Task|a2a:Error result = agent->getTask({id: "task-1"});

if result is a2a:AuthenticationError {
    // 401: the credential is missing, expired, or invalid
} else if result is a2a:AuthorizationError {
    // 403: the credential is valid but not permitted to do this, e.g. a missing scope
}
```

An `AuthenticationError` carries the response's `WWW-Authenticate` challenges in `result.detail()?.data`, as `{"wwwAuthenticate": ["Bearer", ...]}`, which say which scheme the agent wants. Both types are recognized whether the agent answers with an A2A error body or, as a gateway or proxy does, with only the status. The same two types are what fails a `sendStreamingMessage` or `subscribeToTask` that is rejected before any event, and a card that itself sits behind authentication (`resolveAgentCard`).

The specification describes these two conditions without naming an error type, so these two names are this package's own.

## 5. Inspecting a card

`resolveAgentCard` fetches and parses a card without constructing a client — useful for inspecting an agent's skills before deciding to call it:

```ballerina
a2a:AgentCard card = check a2a:resolveAgentCard("https://agent.example.com");
foreach a2a:AgentSkill skill in card.skills {
    io:println(skill.id, ": ", skill.description);
}
```

A card may carry `signatures` (specification section 8.4). They are parsed onto the card but not verified: section 8.4.3's procedure needs a public key only you can supply. Verifying a signature also has to run over the raw body rather than a parsed record, since a record carries defaults the signer never sent; raw-body signature verification is out of scope for this release.

### 5.1 The extended Agent Card

An agent may publish a fuller card to authenticated callers — additional skills, or detail withheld from the public one:

```ballerina
a2a:AgentCard extended = check agent->getExtendedAgentCard();
```

When the held card declares no extended-card support this fails with `UnsupportedOperationError` rather than silently handing back the public card you already had, as specification section 3.3.4 requires.

## 6. Errors

Every operation returns a narrowed `Error`. The nine error types of specification section 5.4 are each a distinct subtype, so a caller matches on the condition rather than on a code:

```ballerina
a2a:Task|a2a:Error result = agent->getTask({id: "task-1"});

if result is a2a:TaskNotFoundError {
    // the agent does not know this task
} else if result is a2a:Error {
    io:println(result.message());
}
```

The nine are `TaskNotFoundError`, `TaskNotCancelableError`, `UnsupportedOperationError`, `ContentTypeNotSupportedError`, `InvalidAgentResponseError`, `VersionNotSupportedError`, `PushNotificationNotSupportedError`, `ExtendedAgentCardNotConfiguredError`, and `ExtensionSupportRequiredError`.

Two more describe a rejected request rather than a failed operation: `AuthenticationError` (401) and `AuthorizationError` (403), see [section 4.4](#44-when-the-agent-rejects-the-credentials).

Anything the protocol does not name — a dropped connection, a malformed body, a response that does not match its declared shape — surfaces as `InternalError`. Two kinds of it say the agent refused the request, so sending it again fails the same way: `InvalidRequestError` for a malformed request or invalid parameters (JSON-RPC -32600 and -32602, also what this client's own checks before sending return), and `MethodNotFoundError` for an operation the agent does not implement (-32601). A check for `InternalError` matches both. No operation returns a bare, unmatchable `error`.

## 7. Serving an agent

This is a complete agent: an executor holding the agent's logic, and a service on an `a2a:RestListener` that hands each operation to an `a2a:DefaultHandler`. The pieces are explained after it.

```ballerina
import ballerina/a2a;
import ballerina/io;

isolated class WeatherExecutor {
    *a2a:AgentExecutor;

    public isolated function execute(a2a:RequestContext context, a2a:TaskUpdater updater)
            returns a2a:Message|a2a:Error? {
        check updater.working();
        check updater.addArtifact([{text: "Sunny, 22°C"}]);
        check updater.complete();
        return;
    }
}

@a2a:ServiceConfig {
    agentCard: {
        name: "Weather Agent",
        description: "Answers weather questions",
        version: "1.0.0",
        provider: {organization: "Example Co", url: "https://example.com"},
        skills: [
            {id: "forecast", name: "Forecast", description: "Multi-day forecasts", tags: ["weather"]}
        ],
        defaultInputModes: ["text"],
        defaultOutputModes: ["text"],
        capabilities: {},
        supportedInterfaces: []
    }
}
isolated service on new a2a:RestListener(9090) {

    private final a2a:DefaultHandler handler = new (new WeatherExecutor());

    isolated function init() {
        io:println("Weather Agent listening on http://localhost:9090");
    }

    isolated resource function post message\:send(a2a:Context context, a2a:SendMessageRequest request)
            returns a2a:Task|a2a:Message|a2a:Error {
        return self.handler.handleSendMessage(context, request);
    }

    isolated resource function post message\:stream(a2a:Context context, a2a:SendMessageRequest request)
            returns stream<a2a:StreamResponse, a2a:Error?>|a2a:Error {
        return self.handler.handleSendStreamingMessage(context, request);
    }

    isolated resource function get tasks/[string id]/subscribe(a2a:Context context, a2a:SubscribeToTaskRequest request)
            returns stream<a2a:StreamResponse, a2a:Error?>|a2a:Error {
        return self.handler.handleSubscribeToTask(context, request);
    }

    isolated resource function get tasks/[string id](a2a:Context context, a2a:GetTaskRequest request)
            returns a2a:Task|a2a:Error {
        return self.handler.handleGetTask(context, request);
    }

    isolated resource function get tasks(a2a:Context context, a2a:ListTasksRequest request)
            returns a2a:ListTasksResponse|a2a:Error {
        return self.handler.handleListTasks(context, request);
    }

    isolated resource function post tasks/[string id]/cancel(a2a:Context context, a2a:CancelTaskRequest request)
            returns a2a:Task|a2a:Error {
        return self.handler.handleCancelTask(context, request);
    }

    isolated resource function post tasks/[string id]/pushNotificationConfigs(a2a:Context context,
            a2a:TaskPushNotificationConfig request)
            returns a2a:TaskPushNotificationConfig|a2a:Error {
        return self.handler.handleCreateTaskPushNotificationConfig(context, request);
    }

    isolated resource function get tasks/[string id]/pushNotificationConfigs/[string configId](a2a:Context context,
            a2a:GetTaskPushNotificationConfigRequest request)
            returns a2a:TaskPushNotificationConfig|a2a:Error {
        return self.handler.handleGetTaskPushNotificationConfig(context, request);
    }

    isolated resource function get tasks/[string id]/pushNotificationConfigs(a2a:Context context,
            a2a:ListTaskPushNotificationConfigsRequest request)
            returns a2a:ListTaskPushNotificationConfigsResponse|a2a:Error {
        return self.handler.handleListTaskPushNotificationConfigs(context, request);
    }

    isolated resource function delete tasks/[string id]/pushNotificationConfigs/[string configId](a2a:Context context,
            a2a:DeleteTaskPushNotificationConfigRequest request)
            returns a2a:Error? {
        return self.handler.handleDeleteTaskPushNotificationConfig(context, request);
    }
}
```

An agent is a service attached to a listener, and it takes four pieces, each with one job:

- **`a2a:AgentExecutor`** is your logic: one `execute` method that drives a task through the `a2a:TaskUpdater` or returns a direct `a2a:Message`.
- **`a2a:DefaultHandler`** is the template behind the operations: where tasks are kept, who may see them, live event fan-out and push delivery. It knows nothing about the wire or the card.
- **`a2a:RestListener`** or **`a2a:JsonRpcListener`** is how requests reach the agent: the port, TLS, authentication, the address the card advertises, stream keep-alives. It holds no agent.
- **The service** carries the agent card and defines the A2A operations the agent supports, each a `resource` function on the route of the HTTP+JSON binding (or, on an `a2a:JsonRpcListener`, a `remote` function named for the JSON-RPC method; see [JSON-RPC](#json-rpc)) that either runs your own code or hands its request to the handler.

A service is served at the path it is declared at, and at `/` when it has none, as with `http:Listener`: `service on new a2a:RestListener(9090)` serves HTTP+JSON at the root, and `service /agents/weather on listener` serves it under `/agents/weather`. The specification does not fix a path; the listener names the binding. The card is always served at `/.well-known/agent-card.json`, with an interface URL that is the address the service is served at, so a client given only the agent's root URL, such as this module's `Client`, finds the right address from the card. Two services cannot share a path on one `http:Listener`, and attaching a second one at a taken path is an error, so two bindings on one `http:Listener` need a path each (`service /rpc` and `service /rest`, say). Each transport is its own listener (`a2a:RestListener`, `a2a:JsonRpcListener`), and one agent behind several of them is published as one card listing every interface (see [JSON-RPC](#json-rpc)).

The operations are the resources `post message\:send`, `post message\:stream`, `get tasks/[string id]/subscribe`, `get tasks/[string id]`, `get tasks`, `post tasks/[string id]/cancel`, `post tasks/[string id]/pushNotificationConfigs`, `get tasks/[string id]/pushNotificationConfigs/[string configId]`, `get tasks/[string id]/pushNotificationConfigs`, `delete tasks/[string id]/pushNotificationConfigs/[string configId]` and `get extendedAgentCard`. On the wire the cancel and subscribe routes are `tasks/{id}:cancel` and `tasks/{id}:subscribe`, as the specification names them; the listener translates, because a Ballerina path parameter cannot carry a suffix. Each resource takes its path parameters, then the operation's request record, and may take an `a2a:Context` among them: `get tasks/[string id](a2a:Context context, a2a:GetTaskRequest request)` or just `get tasks/[string id](a2a:GetTaskRequest request)`. The context says who is calling (the identity authentication established and its authority, the tenant, the headers); leave it out when the operation doesn't need it. A service must define `post message\:send`. An operation it does not define answers `UnsupportedOperationError` (`PushNotificationNotSupportedError` for the push operations). Streaming is one capability and push notifications another, so each group is all or nothing: `message\:stream` with `subscribe`, and the four push operations together.

The agent card comes from `@a2a:ServiceConfig {agentCard: ...}`, whose values must be constants or module-level `final readonly` values, or from an optional `get agentCard()` resource when the card is built from configuration. Define one or the other, not both. `capabilities` and `supportedInterfaces` on the card are placeholders: the listener derives the capabilities from the resources the service defines and the interface from its address, so the published card can never advertise something the agent does not do. The one thing kept from `supportedInterfaces` is a `tenant` declared on the interface of the listener's binding: the published interface carries it, and a request routed under that tenant (`{tenant}/...` under the service's path, or `params.tenant` over JSON-RPC) is served, while any other tenant is refused with `InvalidRequestError` (HTTP 400, or -32602 over JSON-RPC). The tenant is passed to the operations in `a2a:Context.tenant`; tasks are not kept apart by tenant unless a `TaskOwnerResolver` does it.

`service on new a2a:RestListener(9090)` creates the listener, and the Ballerina runtime attaches the service and starts it, so no `main` is needed. To give the listener options (`auth`, TLS, `publicUrl`) or share it between services, declare it at module level, `listener a2a:RestListener agent = new (9090, auth = [...]);`, and write `service on agent`. A listener declared inside `main` does not keep the program alive. A `service class` also works: attach it with `check agent.attach(new WeatherService())` and start the listener with `check agent.'start()` from `main`.

Declaring the service on two listeners, `isolated service on publicListener, internalListener { ... }`, serves the same tasks over both, because the service holds the one handler. A listener serves one agent: a second service on it must declare the same card and use another path, or attaching it is an error. The listener adds authentication, the well-known discovery endpoint, and version and capability gating around your service. Errors are serialized exactly as the client half of this module decodes them. HTTP+JSON and JSON-RPC at protocol version 1.0 are served in this release.

### JSON-RPC

`a2a:JsonRpcListener` serves the same agent over the JSON-RPC binding, at the path the service is declared at, or at `/` when it has none (where `a2a-python` serves it). Where HTTP+JSON addresses an operation by verb and path, JSON-RPC addresses it by method name, so the service defines `remote` functions named for the methods: `sendMessage`, `sendStreamingMessage`, `subscribeToTask`, `getTask`, `listTasks`, `cancelTask`, the four push-notification functions and `getExtendedAgentCard`. Each takes its request record and may take an `a2a:Context`. `getAgentCard` builds the card from configuration and takes no request. It may declare an `a2a:Context`, as `get agentCard` may over HTTP+JSON, but that context is always empty: the card is built once, when the service is attached, so there is no caller yet. The rules for what a service must define are the ones above.

```ballerina
@a2a:ServiceConfig {
    agentCard: {
        name: "Weather Agent",
        description: "Answers weather questions",
        version: "1.0.0",
        provider: {organization: "Example Co", url: "https://example.com"},
        skills: [
            {id: "forecast", name: "Forecast", description: "Multi-day forecasts", tags: ["weather"]}
        ],
        defaultInputModes: ["text"],
        defaultOutputModes: ["text"],
        capabilities: {},
        supportedInterfaces: []
    }
}
isolated service on new a2a:JsonRpcListener(9090) {
    private final a2a:DefaultHandler handler = new (new WeatherExecutor());

    isolated remote function sendMessage(a2a:Context context, a2a:SendMessageRequest request)
            returns a2a:Task|a2a:Message|a2a:Error {
        return self.handler.handleSendMessage(context, request);
    }
}
```

#### JSON-RPC on the wire

- A client calls `POST` on the service's path (`/` when it has none; the card gives the address) with `{"jsonrpc": "2.0", "id": 1, "method": "SendMessage", "params": {...}}` and the `A2A-Version: 1.0` header.
- A failure is a JSON-RPC `error` object on a 200, carrying the specification's code (`-32001` task not found, `-32004` unsupported operation, and so on).
- Streaming methods answer with Server-Sent Events whose every `data` is a complete JSON-RPC response.
- Authentication is the exception, and is answered at the HTTP level, so a client handles credential failures there. When `auth` is configured and the caller's credentials are missing or refused, the listener answers with an HTTP 401 or 403 before it reads the envelope. An `a2a:AuthenticationError` or `a2a:AuthorizationError` with no `code` that the agent's own code returns about its caller, such as a `TaskOwnerResolver` that cannot verify a token, gets the same 401 (with the listener's challenges) or 403, as it does over HTTP+JSON: before any stream opens, and for a notification too.
- The protobuf field names (`task_id`) are accepted next to the lowerCamelCase ones; an object that gives one field in both spellings with different values is refused with `-32602`, since which one won would depend on the order the client wrote them in.
- A batch, a JSON array in place of the request object, is not supported and is refused with `-32600`.
- The extended card carries `Cache-Control: private` and an `ETag`, as over HTTP+JSON.
- A well-formed request without an `id` is a notification, which JSON-RPC never answers: the reply is always an empty 204. It does not say whether the operation ran, because a notification that fails the version, extension, tenant or operation checks, or whose operation returns an error, is answered the same way (a caller that is refused authentication is the exception: it gets its 401 or 403).
- A body that is not a valid JSON-RPC request object (not JSON, no string `method`, or `params` that is neither an object nor an array) is answered with an error whose `id` is `null`, with or without an `id`, as JSON-RPC 2.0 requires.

Both listeners take the same `a2a:ListenerConfiguration` (`auth`, TLS, `publicUrl`, stream timing, `validateInputModes`), so the sections below apply to both listeners.

#### Serving both bindings

To serve one agent over both bindings, build both listeners on one `http:Listener`: the card at `/.well-known/agent-card.json` then lists both interfaces, so both services must declare the same card and define the same capabilities. The interfaces are listed in the order the services were attached, and a client takes the first as preferred (specification 8.3.2); attach the one you want preferred first. They must also agree on `auth`, `publicUrl` and `validateInputModes`. The listener that attaches second takes `auth` and `publicUrl` from the one that attached first when it sets neither, so they are written once; a listener that is built but never attached passes nothing on. Two that set different values are refused when the second attaches, and so are two that differ on `validateInputModes`, since the accepted media types come from the one card and would be enforced over one binding and ignored over the other. So is one attached first without `auth` followed by one with it, since the first would otherwise be served without the authentication its card says the agent has. The card is shared, but task state is not: give both services one `a2a:DefaultHandler` (create it once and pass it to each), or a task created over one binding is not found over the other.

```ballerina
// One handler behind both bindings, so a task created over one is found over the other.
final a2a:DefaultHandler handler = new (new WeatherExecutor());

final http:Listener shared = check new (9090);
listener a2a:RestListener restListener = new (shared);
listener a2a:JsonRpcListener rpcListener = new (shared);

// One card for both services: a module-level `final readonly` value (a `const` of a record type like
// `a2a:AgentCard` is not supported).
final readonly & a2a:AgentCard weatherCard = {
    name: "Weather Agent",
    description: "Answers weather questions",
    version: "1.0.0",
    skills: [{id: "forecast", name: "Forecast", description: "Multi-day forecasts", tags: ["weather"]}],
    defaultInputModes: ["text"],
    defaultOutputModes: ["text"],
    capabilities: {},
    supportedInterfaces: []
};

// Two bindings on one `http:Listener` need a path each: a service declared without one is served at `/`.
@a2a:ServiceConfig {agentCard: weatherCard}
isolated service /rest on restListener {
    isolated resource function post message\:send(a2a:Context context, a2a:SendMessageRequest request)
            returns a2a:Task|a2a:Message|a2a:Error {
        return handler.handleSendMessage(context, request);
    }
    // ... the other operations, each handing its request to `handler`
}

@a2a:ServiceConfig {agentCard: weatherCard}
isolated service /rpc on rpcListener {
    isolated remote function sendMessage(a2a:Context context, a2a:SendMessageRequest request)
            returns a2a:Task|a2a:Message|a2a:Error {
        return handler.handleSendMessage(context, request);
    }
    // ... the other operations, each handing its request to `handler`
}
```

### Bringing your own handler

`a2a:DefaultHandler` is a convenience, not a requirement. A service can answer an operation from any code it likes: define the `resource` function (HTTP+JSON) or `remote` function (JSON-RPC) for it and return the operation's result. Operations the service does not define answer `UnsupportedOperationError`, and the served card advertises only the capabilities its operations imply. To change one operation and keep the rest, hold a `DefaultHandler` in the service and delegate the others to it.

### 7.1 Driving a task

`a2a:TaskUpdater` moves a long-running task through its states from inside `execute`:

```ballerina
check updater.working();
check updater.addArtifact([{text: "partial result"}]);
check updater.requireInput(promptMessage);
check updater.complete();
```

`requireInput` pauses the task at `TASK_STATE_INPUT_REQUIRED`; a later message continuing the same task (see [section 7.2](#72-live-streaming-and-continuing-a-task)) runs `execute` again. Every call is persisted through the attached `a2a:TaskStore`. `requireAuth` is the same shape as `requireInput`, for a task that needs the caller to authorize.

`execute` runs detached from the request that started it, so a slow or long-running agent never blocks a separate `subscribeToTask` call from attaching to the same task's events as they happen. A panic in `execute` is caught and transitions the task to `TASK_STATE_FAILED` with the panic's message, the same as returning an `a2a:Error` does — neither crashes the server or strands the task at whatever state it was left in.

### 7.2 Live streaming and continuing a task

`sendStreamingMessage` and `subscribeToTask` both return a live stream: events arrive as `execute` produces them, not replayed after the fact. Two callers following the same task — a `sendStreamingMessage` caller and a later `subscribeToTask` caller, or several `subscribeToTask` callers — each see every event from the point they attached, in the same order; closing one stream does not affect another (specification section 3.5.2). `subscribeToTask` on a task already in a terminal state is `UnsupportedOperationError`, not a snapshot — there is nothing further it could ever stream (specification section 3.1.6).

A client continues an existing, non-terminal task by setting `message.taskId` on a later `sendMessage`/`sendStreamingMessage` call:

```ballerina
a2a:Task|a2a:Message reply = check agent->sendMessage({
    message: {
        messageId: "msg-2",
        role: a2a:ROLE_USER,
        taskId: pausedTask.id,
        contextId: pausedTask.contextId,
        parts: [{text: "here is the information you asked for"}]
    }
});
```

`execute` runs again against the same task, with the continuing message appended to its `history`. An unrecognized `taskId` is `TaskNotFoundError` — a client cannot name a new task into existence this way (specification section 3.4.2); a `contextId` that disagrees with the task's own is rejected; a task already terminal cannot be continued (`UnsupportedOperationError`), the same rejection a second concurrent message to a task still being driven gets. Any non-terminal state can be continued, not only `TASK_STATE_INPUT_REQUIRED`/`TASK_STATE_AUTH_REQUIRED`.

`sendMessage`'s default behavior is unchanged: it blocks until the task reaches a terminal or interrupted state, or `execute` replies with a direct `a2a:Message`. Set `configuration.returnImmediately: true` to instead get the task back as soon as it exists, without waiting:

```ballerina
a2a:Task submitted = <a2a:Task>check agent->sendMessage({
    message: {messageId: "msg-1", role: a2a:ROLE_USER, parts: [{text: "start this"}]},
    configuration: {returnImmediately: true}
});
```

`execute` keeps running detached either way. There is no backpressure here of the kind a blocking `sendMessage` gives, where every concurrent task holds a worker for its full duration, so a deployment expecting many concurrent long-running tasks under `returnImmediately: true` should plan capacity accordingly. `returnImmediately` has no effect on `sendStreamingMessage`, which already runs detached and streams live regardless (specification's own text); if `execute` replies with a direct `a2a:Message` under `returnImmediately: true`, the caller already holds the task's id from the immediate-return snapshot, so the task completes with that `a2a:Message` as its final `status.message` instead of the task disappearing as if it never existed.

`streamIdleTimeout` on `a2a:ListenerConfiguration` (either listener, default 300 seconds) bounds how long a live stream may sit with no event before the server ends it — the backstop for a client that disconnects without the transport surfacing it as a clean close.

A live stream ends when its task reaches a terminal state or pauses on `TASK_STATE_INPUT_REQUIRED` (specification section 11.7): the client's reply is a new message, and it gets a new stream. A task paused on `TASK_STATE_AUTH_REQUIRED` keeps its stream open, as section 7.6.1 asks, so the client sees the task resume once it has authorized out of band.

`keepAliveInterval` (default 15 seconds, `0` to disable) makes the server send an SSE comment frame (`: keep-alive`) whenever a stream has had nothing to deliver for that long. A long-running agent can easily be quiet for longer than an HTTP idle timeout — Ballerina's defaults are 60 seconds for a listener and 30 for a client — and without keep-alives its stream is cut mid-task even though the task carries on. Keep the interval below the smallest idle timeout in play. The client skips the frames, and they do not count as activity: `streamIdleTimeout` still ends a stream nothing is being produced on.

Given a port, either listener's configuration (`a2a:ListenerConfiguration`) also carries every `http:ListenerConfiguration` field (`timeout`, `secureSocket`, `host`, ...) and applies them to the HTTP listener it creates. Given an already-built `http:Listener` instead, configure that listener when you build it; those fields have nothing to apply to and are ignored.

The interface URL the served card gives clients is built from the request's `Host` header and the scheme the listener really serves: `https` when `secureSocket` is configured, `http` otherwise. When clients do not reach the listener directly, say where they do with `publicUrl`, for a proxy or gateway that terminates TLS or rewrites the host, or for an `http:Listener` passed in whose public address the package cannot know:

```ballerina
listener a2a:RestListener agent = new (9090, publicUrl = "https://agents.example.com/travel");
```

`publicUrl` must start with `http://` or `https://` and carry no query or fragment; a trailing `/` is dropped. `X-Forwarded-*` headers are not consulted, since any caller can send them.

With `validateInputModes = true` on the listener, a message part that states a `mediaType` the card does not declare is answered with `ContentTypeNotSupportedError` (HTTP 400 over HTTP+JSON, JSON-RPC error -32005), per specification sections 3.1.1 and 13. The media types accepted are the card's `defaultInputModes` together with every skill's `inputModes`; a card that declares none accepts everything, and a part with no `mediaType` is never rejected. A mode matches ignoring case and parameters, a bare type such as `text` matches all its subtypes, and `type/*` and `*/*` are wildcards. It is off by default, as in the reference SDKs: turning it on refuses content the agent would otherwise accept.

### 7.3 Task storage

```ballerina
final a2a:DefaultHandler handler = new (new WeatherExecutor(), taskStore = new MyDatabaseTaskStore());
```

`a2a:InMemoryTaskStore` is the default, and its tasks do not survive a restart. Implement `a2a:TaskStore` (`put`, `get`, `list`, `remove`) to back an agent with real storage. `list` must sort by status timestamp, newest first, and omit `artifacts` unless asked.

### 7.4 The extended Agent Card

```ballerina
final a2a:DefaultHandler handler = new (new WeatherExecutor(), extendedAgentCard = richerCard);
```

```ballerina
isolated resource function get extendedAgentCard(a2a:Context context,
        a2a:GetExtendedAgentCardRequest request) returns a2a:AgentCard|a2a:Error {
    return self.handler.handleGetExtendedAgentCard(context, request);
}
```

A service that does not define the `get extendedAgentCard` resource declares `capabilities.extendedAgentCard` as `false`, and a request for it fails with `UnsupportedOperationError`. Defining it flips the capability on and serves the card from `GET extendedAgentCard` under the service's path, or the `GetExtendedAgentCard` method over JSON-RPC (define `getExtendedAgentCard`). The handler returns the `extendedAgentCard` it was configured with, or `ExtendedAgentCardNotConfiguredError` if none was; the listener derives the served capabilities and interfaces the same way as for the public card.

Specification section 13.3 requires this operation to require authentication: an extended card exists to reveal what the *public* card deliberately doesn't. So a service that defines `get extendedAgentCard` (or `getExtendedAgentCard`) must be attached to a listener configured with `auth` ([section 7.7](#77-authenticating-callers)); without it, `attach` returns an error and nothing is served.

### 7.5 Push notifications

An agent can register, read, list and remove a task's webhook configuration, and this listener actually calls it: whenever a task it drives changes — a new state, a new artifact, or a cancellation — every webhook registered for that task gets a POST of the task's current state as a `StreamResponse` — `{"task": {...}}`, the same shape a stream carries (specification section 4.3.3), with media type `application/a2a+json`. Each webhook receives a task's updates in the order they happened. Delivery is fire-and-forget: a webhook that is unreachable or errors does not fail the operation that triggered it, and the agent never waits on one.

A client registers a webhook one of two ways. Inline, attached to a `sendMessage`/`sendStreamingMessage` call — the only channel that works before a task's id is even known, since a config normally has to name an existing `taskId`:

```ballerina
a2a:Task|a2a:Message reply = check agent->sendMessage({
    message: {messageId: "msg-1", role: a2a:ROLE_USER, parts: [{text: "..."}]},
    configuration: {
        taskPushNotificationConfig: {url: "https://client.example.com/webhooks/a2a"}
    }
});
```

Or explicitly, once a `taskId` is already known — the register/read/list/remove operations from [section 3.2](#32-push-notifications):

```ballerina
a2a:TaskPushNotificationConfig config = check agent->createTaskPushNotificationConfig({
    taskId: "task-1",
    url: "https://client.example.com/webhooks/a2a"
});
```

`config.token`, if set, is echoed back as the `X-A2A-Notification-Token` header on every delivery, for correlation. `config.authentication`, if set, becomes a standard `Authorization: <scheme> <credentials>` header on the outbound call.

Delivery uses `a2a:HttpPushNotificationSender` by default, an HTTP POST with a configurable timeout. It rejects a webhook URL that is not `http`/`https`, or whose host is a loopback, link-local, private (RFC 1918), carrier-grade-NAT, or otherwise non-public address — specification section 13.2's SSRF-protection obligation — before ever connecting. A numeric host written in hex or with a leading zero, such as `0x7f.0.0.1` or `0177.0.0.1`, is refused too, since resolvers do not agree on what address it names:

```ballerina
final a2a:DefaultHandler handler = new (new WeatherExecutor(),
    pushSender = new a2a:HttpPushNotificationSender({validateUrl: false, timeout: 5}));
```

A failed delivery is retried with exponential backoff (specification section 13.2): a connection failure, or a `408`, `429`, `500`, `502`, `503` or `504` answer, is retried three times, 1, 2 and then 4 seconds apart. Any other non-2xx answer fails the delivery at once. `retryConfig` takes an `http:RetryConfig` to change that, or `()` to send each update once. A delivery that still fails is logged as a warning; it never fails the operation that triggered it.

`validateUrl: false` is the escape hatch a deployment with a legitimately internal webhook host needs. The check is by URL form, not by resolving the hostname — a name that only resolves to a private address at connect time (DNS rebinding) is not caught; supply your own `a2a:PushNotificationSender` to close that gap with whatever resolution your deployment trusts.

Streaming and push notifications are advertised, and accepted, only when the service defines their resources. To withhold one, leave its resources out: a service without the `message\:stream` and subscribe resources declares `capabilities.streaming` as `false`, and one without the four push-notification resources declares `capabilities.pushNotifications` as `false`. A request for an operation that is not defined is rejected (`UnsupportedOperationError` / `PushNotificationNotSupportedError`), and an inline push config on a send request is rejected too. The card never quietly claims something the server then refuses. Each capability is all or nothing: the two streaming operations (`sendStreamingMessage` and `subscribeToTask`, or `message\:stream` and the subscribe resource) come together, and so do the four push-notification operations. A service that defines only some of a group is refused when it is attached, with an `a2a:InternalError` naming the operations that are missing, so the listener never starts. A service must also define `sendMessage` (`post message\:send`), and the extended card needs `auth` on the listener.

### 7.6 Task ownership and authorization scoping

Specification section 13.1 requires that "clients can only access authorized tasks." With `auth` configured ([section 7.7](#77-authenticating-callers)), each caller owns its own tasks: the owner is the authenticated identity within its authority. Without `auth`, every task is visible to every caller, in one shared pool. Supply a `TaskOwnerResolver` for any other rule:

```ballerina
isolated class TeamOwnerResolver {
    *a2a:TaskOwnerResolver;

    public isolated function resolveOwner(a2a:Context context) returns string?|a2a:Error {
        // Scope by team rather than by individual caller. `identity` and
        // `authority` are what `auth` already verified; a resolver that trusts
        // an unverified header instead is not a security boundary.
        string? caller = context?.identity;
        string[]? authority = context?.authority;
        return caller is string && authority is string[] ? teamOf(authority, caller) : ();
    }
}

final a2a:DefaultHandler handler = new (new WeatherExecutor(), ownerResolver = new TeamOwnerResolver());
```

The resolver is given an `a2a:Context`, not an HTTP request: the `identity` inbound authentication established and the `authority` that vouched for it, the `tenant` the request was routed under, and its `headers` (names lower-cased). The same resolver therefore works for any binding a listener serves. It is configured on the `DefaultHandler`, so every operation that delegates to it shares it.

Once owners are resolved, by `auth` or a resolver, `getTask`, `cancelTask`, `listTasks`, `subscribeToTask`, and the four push-notification config operations all become owner-scoped: a task, or a task's push configs, created under one resolved owner are invisible to every other owner — indistinguishable from not existing at all, per the same section's requirement that a server "MUST NOT reveal the existence of resources the client is not authorized to access." `TaskUpdater` stamps every write with the owner the task was created under, so an agent's own driven updates stay in the right scope automatically.

`()` — a caller with no identity and no resolver, or one a resolver maps to `()` — is its own scope, not a wildcard: every such caller shares one pool, isolated from every named owner but not from each other. A resolver alone does not authenticate anyone: it maps a request to an owner, and trusts whatever it reads. Pair it with `auth` ([section 7.7](#77-authenticating-callers)); when `auth` is configured and no resolver is, the authenticated identity within its authority is the owner, so most agents need no resolver at all.

### 7.7 Authenticating callers

Specification section 7.4 requires a server to authenticate every incoming request. Configure `auth` with the same entries a service's `@http:ServiceConfig` takes; the listener runs the `ballerina/http` listener auth handlers for you:

```ballerina
listener a2a:RestListener agent = new (9090, auth = [
    {
        jwtValidatorConfig: {
            issuer: "https://idp.example.com",
            audience: "my-agent",
            signatureConfig: {jwksConfig: {url: "https://idp.example.com/.well-known/jwks.json"}}
        },
        scopes: ["a2a:invoke"]
    }
]);
```

The four kinds of entry are JWT validation (`jwtValidatorConfig`), OAuth2 token introspection (`oauth2IntrospectionConfig`), and Basic authentication against a file (`fileUserStoreConfig`) or an LDAP (`ldapUserStoreConfig`) user store, each with optional `scopes`. Entries are alternatives: a request that any one accepts is admitted. API-key and mutual-TLS authentication are not covered here; mutual TLS is a `secureSocket` setting on the HTTP listener.

With `auth` set:

- every A2A operation must authenticate; only the public card at `/.well-known/agent-card.json` is open. A path the listener does not serve is a plain `404` without a credential check, since the A2A paths are public in the specification anyway. Authentication comes before every other check, so an unauthenticated caller learns nothing about tasks or tenants;
- a missing or invalid credential is a `401` with a `WWW-Authenticate` challenge for each scheme the entries accept, and a valid one that lacks a required scope is a `403`. Both carry the same `google.rpc.Status` body as any other error, with `ErrorInfo.reason` `UNAUTHENTICATED` or `PERMISSION_DENIED`, and a message that names no resource;
- the rejection happens before the agent runs and before a stream opens, so a rejected `sendStreamingMessage` is a plain `401`, not an event stream;
- the task owner is the authenticated identity within its authority, the provider the entry trusts. The identity is a JWT's `sub` (or `username`) claim, the introspected `sub` (or `username`), or the Basic username. The authority is a JWT entry's pinned `issuer`, or else its key source and the token's `iss`; an introspection entry's endpoint and the token's `iss`; the file user store; or an LDAP entry's server and user search base. A caller sees only its own tasks ([section 7.6](#76-task-ownership-and-authorization-scoping)), and a JWT user `dave` and a Basic user `dave` are different owners. A JWT entry that verifies with an HMAC secret or an in-memory key must set `issuer`, since nothing else in it names its provider. A credential that validates but names no one is rejected, since there is no owner to scope to. An `ownerResolver` configured on the handler takes precedence, and can link accounts across authorities on purpose, for example by returning `context?.identity`.

The card tells a client how to authenticate (specification section 7.3), so `auth` also fills it in. When the card you pass declares neither `securitySchemes` nor `securityRequirements`, both are derived: JWT and OAuth2 introspection entries become an HTTP `Bearer` scheme named `bearerAuth` (with `bearerFormat: "JWT"` only when every Bearer entry is a JWT), file and LDAP entries become an HTTP `Basic` scheme named `basicAuth`, and each entry is its own requirement, in order, carrying its `scopes`. The extended card gets the same. A client given only the agent's URL and `new a2a:InMemoryCredentialStore({"bearerAuth": token})` then authenticates with nothing else written by hand.

If you declare either field yourself, nothing is derived and yours is served as written. That is the way to publish an `oauth2` or `openIdConnect` scheme, which needs your identity provider's URLs, or a scheme enforced by something in front of the listener. Keep what you declare in agreement with what `auth` enforces: the listener enforces `auth`, and the card only advertises.

`auth` applies whether the listener is given a port or an existing `http:Listener`. Serve over HTTPS in production (specification section 7.1); credentials in the clear are only reasonable on localhost.

An `auth` entry that cannot be set up is an error returned from `new a2a:RestListener(...)` or `new a2a:JsonRpcListener(...)`, naming the entry (`RestListenerConfiguration.auth[1] (jwtValidatorConfig) could not be initialised: ...`, or `JsonRpcListenerConfiguration...`), before anything is bound. That includes an identity provider that cannot be reached at start-up when the entry needs it then: a JWT entry whose `jwksConfig` has a `cacheConfig` preloads the keys, and an LDAP entry connects to the server. A JWT entry that verifies with an HMAC `secret` or an in-memory key and sets no `issuer` is refused the same way.

Mind how the JWKS is fetched. Without `jwksConfig.cacheConfig` the identity provider is asked for its keys on every authenticated request, which costs a round trip per call and turns an identity-provider outage into a `401` for every caller. Setting `cacheConfig` avoids that for the keys present at start-up, but `ballerina/jwt` fills that cache once, when the listener starts: a key the provider rotates in later is fetched on every request that uses it, and once `defaultMaxAge` passes the cached keys are gone and the cache is not refilled. Until that is fixed upstream, size `capacity` and `defaultMaxAge` for the life of the process, and expect a per-request fetch for keys rotated in after start-up; restarting the listener refills the cache.

LDAP is passed through to `ballerina/http` and is not covered by this package's tests, which have no LDAP server.
