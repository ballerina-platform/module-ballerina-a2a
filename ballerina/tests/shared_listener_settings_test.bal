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


// Two A2A listeners on one `http:Listener` publish one card, so they must agree on `auth` and `publicUrl`. The one built
// later takes both from the one built earlier when it sets neither, so they are written once.

import ballerina/http;
import ballerina/test;

function sharedAuth() returns http:ListenerAuthConfig[] => [{jwtValidatorConfig: authTestJwtValidator}];

isolated function rpcSendAt(int port, string path, string? authorization) returns http:Response|error {
    http:Client rpcClient = check new (string `http://localhost:${port}`, httpVersion = http:HTTP_1_1);
    map<string> headers = {"A2A-Version": "1.0"};
    if authorization is string {
        headers["Authorization"] = authorization;
    }
    return rpcClient->post(path, {jsonrpc: "2.0", id: "i-1", method: "SendMessage", params: sendParams("m-inherit")},
            headers);
}

@test:Config {}
function testASecondListenerOnASharedHttpListenerInheritsAuthAndPublicUrl() returns error? {
    http:Listener shared = check new (19346);
    RestListener rest = check new (shared, auth = sharedAuth(), publicUrl = "https://agents.example.com/travel");
    JsonRpcListener rpc = check new (shared);
    DefaultHandler handler = new (new CountingAgent());
    check rest.attach(new FullService(handler, rpcTestCard), "rest");
    check rpc.attach(new RpcService(handler, rpcTestCard), "rpc");
    check shared.'start();

    map<string> urls = check interfaceUrls(check fetchCard(19346));
    test:assertEquals(urls["HTTP+JSON"], "https://agents.example.com/travel/rest");
    test:assertEquals(urls["JSONRPC"], "https://agents.example.com/travel/rpc", "the public URL is inherited");

    http:Response refused = check rpcSendAt(19346, "/rpc", ());
    test:assertEquals(refused.statusCode, 401, "the inherited auth is enforced, not just compared");
    http:Response admitted = check rpcSendAt(19346, "/rpc", "Bearer " + check bearerToken("alice"));
    test:assertEquals(admitted.statusCode, 200);
    check shared.gracefulStop();
}

@test:Config {}
function testTwoExplicitPublicUrlsThatDifferAreStillAConflict() returns error? {
    http:Listener shared = check new (19348);
    RestListener rest = check new (shared, publicUrl = "https://one.example.com");
    JsonRpcListener rpc = check new (shared, publicUrl = "https://two.example.com");
    DefaultHandler handler = new (new CountingAgent());
    check rest.attach(new FullService(handler, rpcTestCard), "rest");
    Error? rejected = rpc.attach(new RpcService(handler, rpcTestCard), "rpc");
    test:assertTrue(rejected is InternalError);
    test:assertTrue((<Error>rejected).message().includes("the same `publicUrl`"), (<Error>rejected).message());
}

@test:Config {}
function testWhatAListenerLeavesUnsetIsItsOwnOnceNothingIsPublishedOnTheHttpListener() returns error? {
    http:Listener shared = check new (19349);
    RestListener first = check new (shared, auth = sharedAuth());
    FullService agent = new (new DefaultHandler(new CountingAgent()), rpcTestCard);
    check first.attach(agent, "rest");
    check first.detach(agent);

    // The listener that had `auth` published nothing any more, so a listener built now does not inherit it.
    JsonRpcListener later = check new (shared);
    check later.attach(new RpcService(new DefaultHandler(new CountingAgent()), rpcTestCard), "rpc");
    check shared.'start();
    http:Response response = check rpcSendAt(19349, "/rpc", ());
    test:assertEquals(response.statusCode, 200, "no authentication was inherited from a listener that is gone");
    check shared.gracefulStop();
}

@test:Config {}
function testTwoListenersMustSetTheSameValidateInputModes() returns error? {
    http:Listener shared = check new (19358);
    RestListener strict = check new (shared, validateInputModes = true);
    JsonRpcListener lenient = check new (shared);
    DefaultHandler handler = new (new CountingAgent());
    check strict.attach(new FullService(handler, rpcTestCard), "rest");
    Error? rejected = lenient.attach(new RpcService(handler, rpcTestCard), "rpc");
    test:assertTrue(rejected is InternalError);
    test:assertTrue((<Error>rejected).message().includes("the same `validateInputModes`"), (<Error>rejected).message());

    http:Listener other = check new (19359);
    RestListener firstStrict = check new (other, validateInputModes = true);
    JsonRpcListener secondStrict = check new (other, validateInputModes = true);
    check firstStrict.attach(new FullService(handler, rpcTestCard), "rest");
    check secondStrict.attach(new RpcService(handler, rpcTestCard), "rpc");
}

// Settings pass on only from a listener that attached a service: one that was only built publishes nothing, so its
// `auth` and `publicUrl` must not reach the card or the requests of the next one.
@test:Config {}
function testAListenerThatNeverAttachedPassesNothingOn() returns error? {
    http:Listener shared = check new (19406);
    JsonRpcListener|Error neverAttached = new (shared, publicUrl = "https://never-attached.example",
            auth = [{jwtValidatorConfig: authTestJwtValidator}]);
    test:assertTrue(neverAttached is JsonRpcListener);
    RestListener rest = check new (shared);
    check rest.attach(new FullService(new DefaultHandler(new CountingAgent()), rpcTestCard), "rest");
    check rest.'start();
    map<string> urls = check interfaceUrls(check fetchCard(19406));
    test:assertEquals(urls["HTTP+JSON"], "http://localhost:19406/rest");
    http:Client c = check new ("http://localhost:19406");
    http:Response sent = check c->post("/rest/message:send", rpcSendParams("never-attached"), {"A2A-Version": "1.0"});
    test:assertEquals(sent.statusCode, 200, "the never-attached listener's auth must not apply");
    check rest.immediateStop();
}

// The extended card lists every interface the public card does, whichever binding it is fetched over.
@ServiceConfig {agentCard: rpcTestCard}
isolated service class RestExtendedCardService {
    *Service;

    private final DefaultHandler handler;

    isolated function init(DefaultHandler handler) {
        self.handler = handler;
    }

    isolated resource function post message\:send(Context context, SendMessageRequest request)
            returns Task|Message|Error {
        return self.handler.handleSendMessage(context, request);
    }

    isolated resource function get extendedAgentCard(Context context, GetExtendedAgentCardRequest request)
            returns AgentCard|Error {
        return self.handler.handleGetExtendedAgentCard(context, request);
    }
}

@test:Config {}
function testTheExtendedCardListsEveryInterfaceOverBothBindings() returns error? {
    DefaultHandler handler = new (new CountingAgent(), extendedAgentCard = rpcTestCard);
    http:Listener shared = check new (19405);
    JsonRpcListener rpc = check new (shared, auth = [{jwtValidatorConfig: authTestJwtValidator}]);
    RestListener rest = check new (shared);
    check rpc.attach(new RpcExtendedCardService(handler), "rpc");
    check rest.attach(new RestExtendedCardService(handler), "rest");
    check rpc.'start();
    string authorization = "Bearer " + check bearerToken("alice");

    http:Client c = check new ("http://localhost:19405");
    http:Response overRpc = check c->post("/rpc", {jsonrpc: "2.0", id: 1, method: "GetExtendedAgentCard", params: {}},
            {"A2A-Version": "1.0", "Authorization": authorization});
    json rpcCard = check (check overRpc.getJsonPayload()).result;
    http:Response overRest = check c->get("/rest/extendedAgentCard",
            {"A2A-Version": "1.0", "Authorization": authorization});
    json restCard = check overRest.getJsonPayload();
    foreach json card in [rpcCard, restCard] {
        map<string> urls = check interfaceUrls(card);
        test:assertEquals(urls["JSONRPC"], "http://localhost:19405/rpc", card.toString());
        test:assertEquals(urls["HTTP+JSON"], "http://localhost:19405/rest", card.toString());
    }
    check rpc.immediateStop();
}

// Two listeners attaching on one `http:Listener` at the same moment: the settings are decided under the card
// registry's one lock, so the listener that sets nothing either inherits `auth` and `publicUrl` from the other or is
// the first itself. It is never refused for a mismatch it would not have had one step later. When it is first, the
// one with `auth` is refused, by the rule that a listener attached without `auth` cannot be joined by one with it
// (its card, with the security schemes `auth` derives, is the first difference found).
@test:Config {}
function testTwoListenersAttachingAtOnceNeverRefuseTheOneThatInherits() returns error? {
    foreach int round in 0 ..< 20 {
        http:Listener shared = check new (19373 + round);
        JsonRpcListener withAuth = check new (shared, auth = [{jwtValidatorConfig: authTestJwtValidator}],
                publicUrl = "https://agents.example.com");
        RestListener inheriting = check new (shared);
        DefaultHandler handler = new (new CountingAgent());
        future<error?> firstAttach = start withAuth.attach(new RpcService(handler, rpcTestCard), "rpc");
        future<error?> secondAttach = start inheriting.attach(new FullService(handler, rpcTestCard), "rest");
        error? first = wait firstAttach;
        error? second = wait secondAttach;
        test:assertTrue(second is (), string `round ${round}: the listener that sets nothing was refused: ${
                second is error ? second.message() : ""}`);
        if first is error {
            // Its card carries the security schemes its `auth` derives, which the first card does not.
            test:assertTrue(first.message().startsWith("every a2a:Service attached to one http:Listener must"),
                    first.message());
            continue;
        }
        AgentCard? card = ();
        lock {
            foreach [http:Listener, CardRegistry, CardService] [existing, registry, _] in sharedCardStates {
                if existing === shared {
                    card = registry.served("http", "localhost");
                }
            }
        }
        test:assertTrue(card is AgentCard && card?.securitySchemes !is (), "the second listener took the `auth`");
        test:assertEquals(check interfaceUrls((<AgentCard>card).toJson()),
                {"JSONRPC": "https://agents.example.com/rpc", "HTTP+JSON": "https://agents.example.com/rest"});
    }
}
