# Change Log

This file documents all significant changes made to the Ballerina A2A package across releases.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- [Add `JsonRpcListener`, an A2A server over the JSON-RPC binding](https://github.com/ballerina-platform/ballerina-library/issues/9334)

### Changed

- [**Breaking:** a service declared without a path is now served at `/`, as on `http:Listener`; `a2a:RestListener` previously served it at `/rest`. Declare `service /rest on ...` to keep the old address. Clients that discover the agent from its card are unaffected](https://github.com/ballerina-platform/ballerina-library/issues/9334)

### Fixed

- `ListTasks` treats an empty `contextId`, `pageToken`, `status` or `statusTimestampAfter` as unset, the proto3 default, instead of matching no task or refusing the page token
- An `a2a:AuthenticationError` or `a2a:AuthorizationError` that an `a2a:Client` call inside an operation returned, such as a call to another agent that refused its credentials, is a 500 to the caller, not a 401 or 403 that reads as the caller's own credentials failing
- A `tenant` declared on the agent card's interface is kept on the published card, and requests routed under it are served
- A listener's `detach` keeps a service attached and listed when its endpoint cannot be unmounted, so the detach can be retried
- A 401 that the agent's own code returns about its caller, such as a `TaskOwnerResolver` that cannot verify a token, carries the listener's `WWW-Authenticate` challenges when it has `auth`

## [1.0.0] - 2026-11-30

### Added

- [Introduce `ballerina/a2a`, an A2A (Agent2Agent) protocol client over HTTP+JSON](https://github.com/ballerina-platform/ballerina-library/issues/9158)
- [Add `RestListener`, an A2A server over the HTTP+JSON binding](https://github.com/ballerina-platform/ballerina-library/issues/9333)
- [Add `JsonRpcClient`, an A2A client over the JSON-RPC binding, and `Client`, which speaks whichever of JSON-RPC and HTTP+JSON the Agent Card offers](https://github.com/ballerina-platform/ballerina-library/issues/9914)
- [Add `InvalidRequestError` and `MethodNotFoundError`, kinds of `InternalError` for a request the agent refused](https://github.com/ballerina-platform/ballerina-library/issues/9914)
