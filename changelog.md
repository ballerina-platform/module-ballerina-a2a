# Change Log

This file documents all significant changes made to the Ballerina A2A package across releases.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- [Add `JsonRpcListener`, an A2A server over the JSON-RPC binding](https://github.com/ballerina-platform/ballerina-library/issues/9334)

## [1.0.0] - 2026-11-30

### Added

- [Introduce `ballerina/a2a`, an A2A (Agent2Agent) protocol client over HTTP+JSON](https://github.com/ballerina-platform/ballerina-library/issues/9158)
- [Add `RestListener`, an A2A server over the HTTP+JSON binding](https://github.com/ballerina-platform/ballerina-library/issues/9333)
- [Add `JsonRpcClient`, an A2A client over the JSON-RPC binding, and `Client`, which speaks whichever of JSON-RPC and HTTP+JSON the Agent Card offers](https://github.com/ballerina-platform/ballerina-library/issues/9914)
- [Add `InvalidRequestError` and `MethodNotFoundError`, kinds of `InternalError` for a request the agent refused](https://github.com/ballerina-platform/ballerina-library/issues/9914)
