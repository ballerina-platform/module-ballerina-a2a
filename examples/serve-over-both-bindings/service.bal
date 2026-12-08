// Copyright (c) 2026 WSO2 LLC (http://www.wso2.com).
// WSO2 LLC. licenses this file to you under the Apache License,
// Version 2.0 (the "License"); you may not use this file except
// in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing,
// software distributed under the License is distributed on an
// "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
// KIND, either express or implied.  See the License for the
// specific language governing permissions and limitations
// under the License.

import ballerina/a2a;
import ballerina/http;
import ballerina/io;

configurable int listenerPort = 9090;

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

// One card for both services: a module-level `final readonly` value (a `const` of a record type like
// `a2a:AgentCard` is not supported).
final readonly & a2a:AgentCard weatherCard = {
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
};

// One handler behind both bindings, so a task created over one is found over the other.
final a2a:DefaultHandler handler = new (new WeatherExecutor());

// Both listeners share one HTTP listener, so one card at /.well-known/agent-card.json lists both interfaces,
// in the order the services are attached: JSON-RPC (/rpc) first, then HTTP+JSON (/rest). A service declared
// without a path is served at /, so each declares its own.
final http:Listener shared = check new (listenerPort);
listener a2a:JsonRpcListener rpcListener = new (shared);
listener a2a:RestListener restListener = new (shared);

@a2a:ServiceConfig {agentCard: weatherCard}
isolated service /rpc on rpcListener {

    isolated function init() {
        io:println(string `Weather Agent listening on http://localhost:${listenerPort} (/rpc and /rest)`);
    }

    isolated remote function sendMessage(a2a:Context context, a2a:SendMessageRequest request)
            returns a2a:Task|a2a:Message|a2a:Error {
        return handler.handleSendMessage(context, request);
    }

    isolated remote function sendStreamingMessage(a2a:Context context, a2a:SendMessageRequest request)
            returns stream<a2a:StreamResponse, a2a:Error?>|a2a:Error {
        return handler.handleSendStreamingMessage(context, request);
    }

    isolated remote function subscribeToTask(a2a:Context context, a2a:SubscribeToTaskRequest request)
            returns stream<a2a:StreamResponse, a2a:Error?>|a2a:Error {
        return handler.handleSubscribeToTask(context, request);
    }

    isolated remote function getTask(a2a:Context context, a2a:GetTaskRequest request) returns a2a:Task|a2a:Error {
        return handler.handleGetTask(context, request);
    }

    isolated remote function listTasks(a2a:Context context, a2a:ListTasksRequest request)
            returns a2a:ListTasksResponse|a2a:Error {
        return handler.handleListTasks(context, request);
    }

    isolated remote function cancelTask(a2a:Context context, a2a:CancelTaskRequest request)
            returns a2a:Task|a2a:Error {
        return handler.handleCancelTask(context, request);
    }
}

@a2a:ServiceConfig {agentCard: weatherCard}
isolated service /rest on restListener {

    isolated resource function post message\:send(a2a:Context context, a2a:SendMessageRequest request)
            returns a2a:Task|a2a:Message|a2a:Error {
        return handler.handleSendMessage(context, request);
    }

    isolated resource function post message\:stream(a2a:Context context, a2a:SendMessageRequest request)
            returns stream<a2a:StreamResponse, a2a:Error?>|a2a:Error {
        return handler.handleSendStreamingMessage(context, request);
    }

    isolated resource function get tasks/[string id]/subscribe(a2a:Context context, a2a:SubscribeToTaskRequest request)
            returns stream<a2a:StreamResponse, a2a:Error?>|a2a:Error {
        return handler.handleSubscribeToTask(context, request);
    }

    isolated resource function get tasks/[string id](a2a:Context context, a2a:GetTaskRequest request)
            returns a2a:Task|a2a:Error {
        return handler.handleGetTask(context, request);
    }

    isolated resource function get tasks(a2a:Context context, a2a:ListTasksRequest request)
            returns a2a:ListTasksResponse|a2a:Error {
        return handler.handleListTasks(context, request);
    }

    isolated resource function post tasks/[string id]/cancel(a2a:Context context, a2a:CancelTaskRequest request)
            returns a2a:Task|a2a:Error {
        return handler.handleCancelTask(context, request);
    }
}
