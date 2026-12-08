// Copyright (c) 2026 WSO2 LLC (http://www.wso2.com).
//
// WSO2 LLC. licenses this file to you under the Apache License,
// Version 2.0 (the "License"); you may not use this file except
// in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing,
// software distributed under the License is distributed on an
// "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
// KIND, either express or implied.  See the License for the
// specific language governing permissions and limitations
// under the License.

import ballerina/http;
import ballerina/test;

const int DETACH_TEST_PORT = 19310;

// Detaching the agent must take its interface off the card and free the path,
// so a replacement can be attached.
@test:Config {}
function testDetachTakesTheInterfaceOffTheCard() returns error? {
    RestListener agentListener = check new (DETACH_TEST_PORT);
    FullService first = new (new DefaultHandler(new CountingAgent()), authTestCard);
    check agentListener.attach(first, "rpc");
    check agentListener.'start();
    http:Client cardClient = check new (string `http://localhost:${DETACH_TEST_PORT}`, cache = {enabled: false});

    http:Response before = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(before.statusCode, 200);

    check agentListener.detach(first);
    http:Response after = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(after.statusCode, 404, "a detached agent's card must no longer be served");

    check agentListener.attach(new FullService(new DefaultHandler(new CountingAgent()), authTestCard), "rpc");
    json card = check cardClient->get("/.well-known/agent-card.json");
    json[] interfaces = check (check card.supportedInterfaces).ensureType();
    test:assertEquals(interfaces.length(), 1, "the replacement is the only interface");
    check agentListener.gracefulStop();
}

const int RETRY_ATTACH_TEST_PORT = 19313;

isolated service class RootBlocker {
    *http:Service;

    isolated resource function get [string... path]() returns string => "taken";
}

// If mounting the card service fails, a retried attach must mount it, or the
// agent is served without a card to discover it by.
@test:Config {}
function testARetriedAttachMountsTheCardAfterTheCardServiceFailed() returns error? {
    http:Listener shared = check new (RETRY_ATTACH_TEST_PORT);
    RootBlocker blocker = new;
    check shared.attach(blocker, CARD_BASE_PATH);
    RestListener agentListener = check new (shared);
    FullService agent = new (new DefaultHandler(new CountingAgent()), authTestCard);

    error? first = agentListener.attach(agent, "rpc");
    test:assertTrue(first is error, "the card service cannot mount while its path is taken");

    check shared.detach(blocker);
    check agentListener.attach(agent, "rpc");
    check shared.'start();
    http:Client cardClient = check new (string `http://localhost:${RETRY_ATTACH_TEST_PORT}`, cache = {enabled: false});
    http:Response card = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(card.statusCode, 200, "the retried attach must mount the card");
    check shared.gracefulStop();
}

const int DETACH_RPC_TEST_PORT = 19311;
const int DETACH_SHARED_TEST_PORT = 19312;

@test:Config {}
function testDetachTakesTheJsonRpcInterfaceOffTheCard() returns error? {
    JsonRpcListener agentListener = check new (DETACH_RPC_TEST_PORT);
    SendOnlyRpcService first = new;
    check agentListener.attach(first, "rpc");
    check agentListener.'start();
    http:Client cardClient = check new (string `http://localhost:${DETACH_RPC_TEST_PORT}`, cache = {enabled: false});

    check agentListener.detach(first);
    http:Response after = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(after.statusCode, 404, "a detached agent's card must no longer be served");

    check agentListener.attach(new SendOnlyRpcService(), "rpc");
    http:Response again = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(again.statusCode, 200, "the path is free for a replacement");
    check agentListener.gracefulStop();
}

const int DETACH_OTHER_RPC_TEST_PORT = 19317;

// Detaching a service that is not the attached one leaves the attached one served.
@test:Config {}
function testDetachingAnotherServiceKeepsTheAttachedJsonRpcOne() returns error? {
    JsonRpcListener agentListener = check new (DETACH_OTHER_RPC_TEST_PORT);
    check agentListener.attach(new SendOnlyRpcService(), "rpc");
    check agentListener.'start();
    http:Client cardClient = check new (string `http://localhost:${DETACH_OTHER_RPC_TEST_PORT}`,
            cache = {enabled: false});

    check agentListener.detach(new SendOnlyRpcService());
    http:Response after = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(after.statusCode, 200, "the attached agent's card must still be served");
    check agentListener.gracefulStop();
}

isolated function cardStatesOf(http:Listener httpListener) returns int {
    lock {
        int count = 0;
        foreach [http:Listener, CardRegistry, CardService] [existingListener, _, _] in sharedCardStates {
            if existingListener === httpListener {
                count += 1;
            }
        }
        return count;
    }
}

const int RELEASE_CARD_STATE_TEST_PORT = 19327;

// The card state is kept per http:Listener, so it goes when the last binding
// does: an application that attaches and detaches listeners must not keep
// every one it ever used reachable.
@test:Config {}
function testTheSharedCardStateIsReleasedWithItsLastBinding() returns error? {
    http:Listener shared = check new (RELEASE_CARD_STATE_TEST_PORT);
    RestListener restListener = check new (shared);
    JsonRpcListener rpcListener = check new (shared);
    DefaultHandler handler = new (new CountingAgent());
    FullService restService = new (handler, authTestCard);
    RpcService rpcService = new (handler, authTestCard);
    check restListener.attach(restService, "rest");
    check rpcListener.attach(rpcService, "rpc");
    test:assertEquals(cardStatesOf(shared), 1, "both bindings share one card state");

    check restListener.detach(restService);
    test:assertEquals(cardStatesOf(shared), 1, "the JSON-RPC binding is still served");
    check rpcListener.detach(rpcService);
    test:assertEquals(cardStatesOf(shared), 0, "the last binding takes the card state with it");

    check rpcListener.attach(new RpcService(handler, authTestCard), "rpc");
    test:assertEquals(cardStatesOf(shared), 1, "a later attach builds the state afresh");
    check shared.'start();
    http:Client cardClient = check new (string `http://localhost:${RELEASE_CARD_STATE_TEST_PORT}`,
            cache = {enabled: false});
    http:Response card = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(card.statusCode, 200, "and serves the card again");
    check shared.gracefulStop();
}

// Two listeners on one http:Listener share the card: detaching one leaves the
// other's interface.
@test:Config {}
function testDetachingOneTransportKeepsTheOther() returns error? {
    http:Listener shared = check new (DETACH_SHARED_TEST_PORT);
    RestListener restListener = check new (shared);
    JsonRpcListener rpcListener = check new (shared);
    DefaultHandler handler = new (new CountingAgent());
    check restListener.attach(new FullService(handler, authTestCard), "rest");
    RpcService rpcService = new (handler, authTestCard);
    check rpcListener.attach(rpcService, "rpc");
    check shared.'start();
    http:Client cardClient = check new (string `http://localhost:${DETACH_SHARED_TEST_PORT}`, cache = {enabled: false});

    check rpcListener.detach(rpcService);
    json card = check cardClient->get("/.well-known/agent-card.json");
    json[] interfaces = check (check card.supportedInterfaces).ensureType();
    test:assertEquals(interfaces.length(), 1, "only the HTTP+JSON interface is left");
    test:assertEquals(check interfaces[0].protocolBinding, "HTTP+JSON");
    check shared.gracefulStop();
}

const int RETRY_RPC_ATTACH_TEST_PORT = 19314;

@test:Config {}
function testARetriedJsonRpcAttachMountsTheCardAfterTheCardServiceFailed() returns error? {
    http:Listener shared = check new (RETRY_RPC_ATTACH_TEST_PORT);
    RootBlocker blocker = new;
    check shared.attach(blocker, CARD_BASE_PATH);
    JsonRpcListener agentListener = check new (shared);
    SendOnlyRpcService agent = new;

    error? first = agentListener.attach(agent, "rpc");
    test:assertTrue(first is error, "the card service cannot mount while its path is taken");

    check shared.detach(blocker);
    check agentListener.attach(agent, "rpc");
    check shared.'start();
    http:Client cardClient = check new (string `http://localhost:${RETRY_RPC_ATTACH_TEST_PORT}`, cache = {enabled: false});
    http:Response card = check cardClient->get("/.well-known/agent-card.json");
    test:assertEquals(card.statusCode, 200, "the retried attach must mount the card");
    check shared.gracefulStop();
}

// A dispatcher that cannot be unmounted is still serving, so its service stays attached and listed, and the detach
// can be tried again; only an unmount that worked takes it off.
isolated service class NoopDispatcher {
    *http:Service;

    isolated resource function get .() returns string => "noop";
}

isolated function failingUnmount(http:Listener httpListener, http:Service dispatcher) returns error? =>
    error("the dispatcher could not be unmounted");

isolated function succeedingUnmount(http:Listener httpListener, http:Service dispatcher) returns error? => ();

@test:Config {}
function testADetachThatCannotUnmountKeepsTheServiceAttached() returns error? {
    http:Listener httpListener = check new (19407);
    Service a2aService = new RpcService(rpcHandler, rpcTestCard);
    AttachedService[] attached = [{agentService: a2aService, dispatcher: new NoopDispatcher(), mountPath: "rpc"}];
    AttachedService?|error failed = takeAttached(attached, a2aService, httpListener, failingUnmount);
    test:assertTrue(failed is error);
    test:assertEquals(attached.length(), 1, "a service whose dispatcher is still mounted must stay attached");
    AttachedService?|error retried = takeAttached(attached, a2aService, httpListener, succeedingUnmount);
    test:assertTrue(retried is AttachedService);
    test:assertEquals(attached.length(), 0);
}
