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


// The public discovery card, served at the root of the listener whichever
// bindings are attached beneath it.

import ballerina/http;
import ballerina/log;

# The card of the agent a listener serves, the bindings it is served over, and
# the settings those bindings share: one `http:Listener` publishes one card, so
# the listeners on it authenticate callers the same way, through one
# authenticator, and are reached at one public URL.
isolated class CardRegistry {
    private AgentCard? card = ();
    private (http:ListenerAuthConfig[] & readonly)? auth = ();
    private ListenerAuthenticator? authenticator = ();
    private string? publicUrl = ();
    private boolean validateInputModes = false;
    private string[][] bindings = [];

    # Records a service's card and binding, and works out the settings it is
    # served with.
    #
    # The first binding's settings are the card's. A later one that sets no
    # `auth` or no `publicUrl` takes the card's, and one with the card's `auth`
    # shares its authenticator, so a JWKS is fetched and cached once, and a
    # token is introspected once, whichever binding it arrives on. Only
    # listeners that attached a service are here, so one that was built and
    # never attached passes nothing on. Everything is decided under this
    # object's lock, so two listeners attaching at once cannot both take
    # themselves for the first.
    #
    # A later binding must then carry the same card, `auth`, `publicUrl` and
    # `validateInputModes`. One attached first without `auth`, followed by one
    # with it, is refused: the first would otherwise be served without the
    # authentication its card says the agent has.
    #
    # + httpListener - The listener the card is published on
    # + interfaceScheme - The scheme that listener serves
    # + supplied - The card the service declared
    # + capabilities - What the service's operations imply
    # + protocolBinding - The binding, e.g. `HTTP+JSON`
    # + mountPath - The path it is mounted at
    # + auth - The listener's own `auth`, if any
    # + publicUrl - The listener's own public URL, already normalised, if any
    # + authenticator - The authenticator built from the listener's own `auth`, if any
    # + validateInputModes - Whether the listener checks message parts against the card's input modes
    # + extendedCardRefusal - The message for a service that defines the extended card with no `auth` in effect
    # + return - The settings and cards the binding is served with, or an
    #            `a2a:InternalError` if the extended card would be served
    #            without `auth`, the card, `auth`, `publicUrl` or
    #            `validateInputModes` differs, or the path is taken
    isolated function add(http:Listener httpListener, string interfaceScheme, AgentCard & readonly supplied,
            Capabilities & readonly capabilities, string protocolBinding, string mountPath, ReadonlyAuth auth,
            string? publicUrl, ListenerAuthenticator? authenticator, boolean validateInputModes,
            string extendedCardRefusal) returns CardBinding|Error {
        lock {
            boolean first = self.card is ();
            ReadonlyAuth effectiveAuth = first ? auth : auth ?: self.auth;
            string? effectivePublicUrl = first ? publicUrl : publicUrl ?: self.publicUrl;
            // The authenticator belongs to the `auth` it was built from, so it is shared only when that is the `auth`
            // in use.
            ListenerAuthenticator? effectiveAuthenticator =
                !first && (auth is () || (auth == self.auth && self.authenticator !is ()))
                ? self.authenticator : authenticator;
            // Refused before anything is bound: [specification section 13.3](https://a2a-protocol.org/latest/specification/#133-extended-agent-card-access-control)
            // says `GetExtendedAgentCard` MUST require authentication, so a service that would serve it to anyone
            // must not start.
            if capabilities.extendedAgentCard && effectiveAuthenticator is () {
                return error InternalError(extendedCardRefusal, message = extendedCardRefusal);
            }
            ServedCards cards = new (effectiveAuth, capabilities, protocolBinding, httpListener, interfaceScheme);
            AgentCard & readonly served = cards.publicCard(supplied).cloneReadOnly();
            AgentCard? existing = self.card;
            if existing is AgentCard {
                string? mismatch = ();
                if withoutInterfaces(existing).toJson() != withoutInterfaces(served).toJson() {
                    mismatch = "declare the same agent card and define the same "
                        + "capabilities (streaming, push notifications, extended card)";
                } else if effectiveAuth != self.auth {
                    mismatch = "be on listeners that configure the same `auth`";
                } else if effectivePublicUrl != self.publicUrl {
                    mismatch = "be on listeners that set the same `publicUrl`";
                } else if validateInputModes != self.validateInputModes {
                    // The accepted media types come from the shared card, so one binding would enforce it and the
                    // other ignore it.
                    mismatch = "be on listeners that set the same `validateInputModes`";
                }
                if mismatch is string {
                    string msg = "every a2a:Service attached to one http:Listener must " + mismatch
                        + ", since they publish one agent card";
                    return error InternalError(msg, message = msg);
                }
            }
            foreach string[] binding in self.bindings {
                if binding[1] == mountPath {
                    string msg = string `an a2a:Service is already attached at /${mountPath}`;
                    if mountPath == "" {
                        // A service declared without a path is served at the root, so two of them on one
                        // `http:Listener` -- one per binding -- meet there.
                        msg += "; declare a path on each service, such as `service /rpc` and `service /rest`";
                    }
                    return error InternalError(msg, message = msg);
                }
            }
            self.card = served;
            self.auth = effectiveAuth;
            self.authenticator = effectiveAuthenticator;
            self.publicUrl = effectivePublicUrl;
            self.validateInputModes = validateInputModes;
            // The tenant the service declared on this binding's interface, if any, stays on the interface.
            self.bindings.push([protocolBinding, mountPath, declaredTenant(served, protocolBinding) ?: ""]);
            return new (cards, served, effectiveAuthenticator, effectivePublicUrl);
        }
    }

    # + return - Whether no binding is left
    isolated function isEmpty() returns boolean {
        lock {
            return self.bindings.length() == 0;
        }
    }

    # Forgets the binding at a path, and the card once no binding is left.
    #
    # + mountPath - The path the binding was mounted at
    isolated function remove(string mountPath) {
        lock {
            self.bindings = from string[] binding in self.bindings where binding[1] != mountPath select binding;
            if self.bindings.length() == 0 {
                self.card = ();
                self.auth = ();
                self.authenticator = ();
                self.publicUrl = ();
                self.validateInputModes = false;
            }
        }
    }

    # + interfaceScheme - The scheme the listener serves
    # + host - The `Host` the request named, used when no public URL is set
    # + return - The public card with one interface per attached binding, or `()` before any attach
    isolated function served(string interfaceScheme, string host) returns AgentCard? {
        lock {
            AgentCard? card = self.card;
            if card is () {
                return;
            }
            AgentCard copy = {...card.clone()};
            copy.supportedInterfaces = interfacesAt(self.bindings.clone(), self.publicUrl, interfaceScheme, host);
            return copy.clone();
        }
    }

    # + interfaceScheme - The scheme the listener serves
    # + host - The `Host` the request named, used when no public URL is set
    # + return - One interface per attached binding, in the order they were attached
    isolated function interfaces(string interfaceScheme, string host) returns AgentInterface[] {
        lock {
            return interfacesAt(self.bindings.clone(), self.publicUrl, interfaceScheme, host);
        }
    }
}

# The interfaces of the bindings attached on one `http:Listener`.
#
# + bindings - Each binding's `[protocolBinding, mountPath, tenant]`, the tenant empty when none was declared
# + publicUrl - The listeners' public URL, if set
# + interfaceScheme - The scheme the listener serves
# + host - The `Host` the request named, used when no public URL is set
# + return - One interface per binding, in the order they were attached
isolated function interfacesAt(string[][] bindings, string? publicUrl, string interfaceScheme, string host)
        returns AgentInterface[] {
    string baseUrl = interfaceUrlFor(publicUrl, interfaceScheme, host);
    AgentInterface[] interfaces = [];
    foreach string[] binding in bindings {
        AgentInterface iface = {url: interfaceUrlAt(baseUrl, binding[1]), protocolBinding: binding[0],
            protocolVersion: A2A_PROTOCOL_VERSION};
        if binding[2] != "" {
            iface.tenant = binding[2];
        }
        interfaces.push(iface);
    }
    return interfaces;
}

# Every interface published on an `http:Listener`, as its card lists them.
#
# + httpListener - The listener the card is served on
# + interfaceScheme - The scheme the listener serves
# + host - The `Host` the request named, used when no public URL is set
# + return - The interfaces, or `()` when no A2A listener has attached on it
isolated function sharedInterfaces(http:Listener httpListener, string interfaceScheme, string host)
        returns AgentInterface[]? {
    CardRegistry? found = ();
    lock {
        foreach [http:Listener, CardRegistry, CardService] [existingListener, registry, _] in sharedCardStates {
            if existingListener === httpListener {
                found = registry;
                break;
            }
        }
    }
    return found is CardRegistry ? found.interfaces(interfaceScheme, host) : ();
}

# A card with its interface list emptied, for comparing two services' cards
# whose interfaces differ only in the binding their listener speaks.
#
# + card - The card
# + return - A copy without `supportedInterfaces` entries
isolated function withoutInterfaces(AgentCard card) returns AgentCard {
    AgentCard copy = {...card.clone()};
    copy.supportedInterfaces = [];
    return copy;
}

// Listeners built on one `http:Listener` publish one card between them, so the
// registry and the card service are kept per `http:Listener`: whichever
// listener attaches first creates and mounts them, the others only add their
// interface, and the last one to detach releases them.
isolated [http:Listener, CardRegistry, CardService][] sharedCardStates = [];

# A listener's `auth`, frozen.
type ReadonlyAuth (http:ListenerAuthConfig[] & readonly)?;

# What a binding is served with, once `addCardBinding` has entered it on the card.
isolated class CardBinding {
    # Derives the cards the binding serves
    final ServedCards cards;
    # The public card, as the binding's dispatcher holds it
    final AgentCard & readonly served;
    # The authenticator in effect, the listener's own or the one shared on the `http:Listener`
    final ListenerAuthenticator? authenticator;
    # The public URL in effect, the listener's own or the one shared on the `http:Listener`
    final string? publicUrl;

    isolated function init(ServedCards cards, AgentCard & readonly served, ListenerAuthenticator? authenticator,
            string? publicUrl) {
        self.cards = cards;
        self.served = served;
        self.authenticator = authenticator;
        self.publicUrl = publicUrl;
    }
}

# Adds an interface to the card served on an `http:Listener`, creating the card
# state and mounting its card service when it is the first, and works out the
# settings the binding is served with (`CardRegistry.add`).
#
# Everything happens under the lock that records the state, so a concurrent
# attach sees either no card state or one whose card service is mounted, and
# never one that is being released. A card service that fails to mount is not
# recorded, so the next attach tries again.
#
# + httpListener - The listener the cards are served on
# + interfaceScheme - The scheme the listener serves
# + supplied - The card the service declared
# + capabilities - What the service's operations imply
# + protocolBinding - The binding, e.g. `HTTP+JSON`
# + mountPath - The path it is mounted at
# + auth - The listener's own `auth`, if any
# + publicUrl - The listener's own public URL, if any
# + authenticator - The authenticator built from the listener's own `auth`, if any
# + validateInputModes - Whether the listener checks message parts against the card's input modes
# + extendedCardRefusal - The message for a service that defines the extended card with no `auth` in effect
# + return - What the binding is served with, or an `a2a:Error` if `CardRegistry.add` refuses it or the card service
#            cannot be mounted
isolated function addCardBinding(http:Listener httpListener, string interfaceScheme, AgentCard & readonly supplied,
        Capabilities & readonly capabilities, string protocolBinding, string mountPath, ReadonlyAuth auth,
        string? publicUrl, ListenerAuthenticator? authenticator, boolean validateInputModes,
        string extendedCardRefusal) returns CardBinding|Error {
    lock {
        foreach [http:Listener, CardRegistry, CardService] [existingListener, registry, _] in sharedCardStates {
            if existingListener === httpListener {
                return registry.add(httpListener, interfaceScheme, supplied, capabilities, protocolBinding, mountPath,
                        auth, publicUrl, authenticator, validateInputModes, extendedCardRefusal);
            }
        }
        CardRegistry registry = new;
        CardBinding added = check registry.add(httpListener, interfaceScheme, supplied, capabilities, protocolBinding,
                mountPath, auth, publicUrl, authenticator, validateInputModes, extendedCardRefusal);
        CardService cardService = new (registry, interfaceScheme);
        error? mounted = httpListener.attach(cardService, CARD_BASE_PATH);
        if mounted is error {
            return wrapTransportError(mounted);
        }
        sharedCardStates.push([httpListener, registry, cardService]);
        return added;
    }
}

# Takes an interface off the card served on an `http:Listener`, and the card
# service with it when no interface is left. A no-op when no A2A listener has
# attached on it, so a detach never creates card state.
#
# The state is kept when the card service cannot be detached, so a later
# attach still finds it mounted.
#
# + httpListener - The listener the cards are served on
# + mountPath - The interface's mount path
isolated function removeCardBinding(http:Listener httpListener, string mountPath) {
    lock {
        foreach int i in 0 ..< sharedCardStates.length() {
            [http:Listener, CardRegistry, CardService] [existingListener, registry, cardService] =
                    sharedCardStates[i];
            if existingListener !== httpListener {
                continue;
            }
            registry.remove(mountPath);
            if registry.isEmpty() {
                error? detached = httpListener.detach(cardService);
                if detached is error {
                    log:printWarn("could not detach the agent card service", 'error = detached);
                } else {
                    _ = sharedCardStates.remove(i);
                }
            }
            break;
        }
    }
}


# The path the public Agent Card is served at (specification section 8.2). The
# card service is mounted at exactly this path, and not at `/` with a resource
# for it, so that the root stays free for a binding that is declared at `/`.
final readonly & string[] CARD_BASE_PATH = [".well-known", "agent-card.json"];

# Reads the path a service was declared at, as the runtime passes it to `attach`:
# nothing for `service on listener` and an empty array for `service / on listener`,
# both the root, as on an `http:Listener`; the segments of
# `service /agents/travel on listener`.
#
# + name - The `name` the runtime passed to `attach`
# + return - The path without a leading slash, empty for the root, or an `a2a:Error`
#            for a segment that is empty or holds a slash
isolated function mountPathOf(string[]|string? name) returns string|Error {
    if name is () {
        return "";
    }
    string[] segments;
    if name is string {
        segments = from string segment in re `/`.split(name)
            where segment != ""
            select segment;
    } else {
        foreach string segment in name {
            if segment == "" || segment.includes("/") {
                string msg = string `"${segment}" is not a usable path segment for an a2a:Service`;
                return error InternalError(msg, message = msg);
            }
        }
        segments = name;
    }
    return string:'join("/", ...segments);
}

# Attaches a service to an `http:Listener` at a path.
#
# + httpListener - The listener
# + httpService - The service
# + mountPath - The path, empty for the root
# + return - The error `http:Listener.attach` raised, if any
isolated function attachAt(http:Listener httpListener, http:Service httpService, string mountPath) returns error? {
    if mountPath == "" {
        return httpListener.attach(httpService);
    }
    return httpListener.attach(httpService, re `/`.split(mountPath));
}

# The address of an interface mounted at a path under a base URL.
#
# + baseUrl - The listener's public URL, without a trailing slash
# + mountPath - The interface's path, empty for the root
# + return - The URL the card gives for the interface
isolated function interfaceUrlAt(string baseUrl, string mountPath) returns string =>
    mountPath == "" ? baseUrl : string `${baseUrl}/${mountPath}`;

# Serves the public Agent Card at `/.well-known/agent-card.json` (specification
# section 8.2). Public: it is the one path that needs no authentication. Any
# other path outside a mounted binding gets the HTTP module's own 404 or 405.
isolated service class CardService {
    *http:Service;

    private final CardRegistry registry;
    private final string interfaceScheme;

    isolated function init(CardRegistry registry, string interfaceScheme) {
        self.registry = registry;
        self.interfaceScheme = interfaceScheme;
    }

    isolated resource function get .(http:Request req) returns http:Response|http:NotFound {
        string|http:HeaderNotFoundError host = req.getHeader("Host");
        AgentCard? card = self.registry.served(self.interfaceScheme, host is string ? host : "");
        if card is () {
            return http:NOT_FOUND;
        }
        return cardHttpResponse(card);
    }
}
