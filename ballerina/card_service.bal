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

# The card of the agent a listener serves, and the bindings it is served over.
isolated class CardRegistry {
    private AgentCard? card = ();
    private (http:ListenerAuthConfig[] & readonly)? auth = ();
    private string? publicUrl = ();
    private boolean validateInputModes = false;
    private string[][] bindings = [];

    # Records a service's card and binding.
    #
    # The bindings on one `http:Listener` publish one card, so a second binding
    # must carry the same card, authenticate callers the same way and be
    # reached at the same public URL.
    #
    # + served - The derived card the service will be served with
    # + protocolBinding - The binding, e.g. `HTTP+JSON`
    # + mountPath - The path it is mounted at
    # + auth - The listener's `auth`, if any
    # + publicUrl - The listener's public URL, if any
    # + validateInputModes - Whether the listener checks message parts against the card's input modes
    # + return - An `a2a:InternalError` if the card, `auth` or `publicUrl`
    #            differs, or the path is taken
    isolated function add(AgentCard served, string protocolBinding, string mountPath,
            (http:ListenerAuthConfig[] & readonly)? auth, string? publicUrl, boolean validateInputModes)
            returns Error? {
        json servedWithoutInterfaces = withoutInterfaces(served).toJson();
        // The tenant the service declared on this binding's interface, if any, stays on the interface.
        string tenant = declaredTenant(served, protocolBinding) ?: "";
        lock {
            AgentCard? existing = self.card;
            if existing is AgentCard {
                string? mismatch = ();
                if withoutInterfaces(existing).toJson() != servedWithoutInterfaces {
                    mismatch = "declare the same agent card and define the same "
                        + "capabilities (streaming, push notifications, extended card)";
                } else if auth != self.auth {
                    mismatch = "be on listeners that configure the same `auth`";
                } else if publicUrl != self.publicUrl {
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
            self.card = served.cloneReadOnly();
            self.auth = auth;
            self.publicUrl = publicUrl;
            self.validateInputModes = validateInputModes;
            self.bindings.push([protocolBinding, mountPath, tenant]);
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

# The `auth`, `publicUrl` and authenticator of the first A2A listener that attached a service on an `http:Listener`. A
# listener on the same `http:Listener` that sets neither `auth` nor `publicUrl` takes them when it attaches, since the
# listeners publish one card and must agree on both, and one with the same `auth` shares the authenticator, so an
# identity provider is asked once and not once per binding. A listener that was only built, and never attached, passes
# nothing on. Only a listener built on an `http:Listener` of the application's own is recorded: one that makes its own
# has nobody to share it with.
isolated [http:Listener, ReadonlyAuth, string?, ListenerAuthenticator?][] sharedListenerSettings = [];

# A listener's `auth`, frozen.
type ReadonlyAuth (http:ListenerAuthConfig[] & readonly)?;

# What a listener on `httpListener` serves a service with, once the settings it leaves unset are taken from the listener
# that attached on it before.
#
# Only the listener that attaches later inherits. One attached first without `auth`, followed by one with it, is still
# refused when the second attaches: a service must not end up without the authentication its card was said to have.
#
# + httpListener - What the listener is built on
# + auth - The `auth` the listener was given, if any
# + publicUrl - The `publicUrl` the listener was given, already normalised, if any
# + authenticator - The authenticator built from `auth`, if any
# + return - The `auth`, the `publicUrl` and the authenticator to serve with
isolated function inheritedSettings(http:Listener httpListener, ReadonlyAuth auth, string? publicUrl,
        ListenerAuthenticator? authenticator) returns [ReadonlyAuth, string?, ListenerAuthenticator?] {
    ReadonlyAuth earlierAuth = ();
    string? earlierPublicUrl = ();
    ListenerAuthenticator? earlierAuthenticator = ();
    boolean found = false;
    lock {
        foreach [http:Listener, ReadonlyAuth, string?, ListenerAuthenticator?] [existing, existingAuth,
                existingPublicUrl, existingAuthenticator] in sharedListenerSettings {
            if existing === httpListener {
                earlierAuth = existingAuth;
                earlierPublicUrl = existingPublicUrl;
                earlierAuthenticator = existingAuthenticator;
                found = true;
                break;
            }
        }
    }
    if !found {
        return [auth, publicUrl, authenticator];
    }
    ReadonlyAuth effectiveAuth = auth ?: earlierAuth;
    // The authenticator belongs to the `auth` it was built from, so it is shared only when that is the `auth` in use.
    ListenerAuthenticator? effectiveAuthenticator = auth is () || (auth == earlierAuth && earlierAuthenticator !is ())
        ? earlierAuthenticator : authenticator;
    return [effectiveAuth, publicUrl ?: earlierPublicUrl, effectiveAuthenticator];
}

# Records the settings a listener attached a service with on an `http:Listener`, unless an earlier one already did.
#
# + httpListener - The listener the A2A listener was built on
# + auth - The `auth` the service was attached with
# + publicUrl - The normalised `publicUrl` the service was attached with
# + authenticator - The authenticator for that `auth`, if any
isolated function rememberSharedSettings(http:Listener httpListener, (http:ListenerAuthConfig[] & readonly)? auth,
        string? publicUrl, ListenerAuthenticator? authenticator) {
    lock {
        foreach [http:Listener, ReadonlyAuth, string?, ListenerAuthenticator?] [existing, _, _, _] in
                sharedListenerSettings {
            if existing === httpListener {
                return;
            }
        }
        sharedListenerSettings.push([httpListener, auth, publicUrl, authenticator]);
    }
}

# Adds an interface to the card served on an `http:Listener`, creating the card
# state and mounting its card service when it is the first.
#
# Everything happens under the lock that records the state, so a concurrent
# attach sees either no card state or one whose card service is mounted, and
# never one that is being released. A card service that fails to mount is not
# recorded, so the next attach tries again.
#
# + httpListener - The listener the cards are served on
# + interfaceScheme - The scheme the listener serves
# + served - The derived card the service will be served with
# + protocolBinding - The binding, e.g. `HTTP+JSON`
# + mountPath - The path it is mounted at
# + auth - The listener's `auth`, if any
# + publicUrl - The listener's public URL, if any
# + validateInputModes - Whether the listener checks message parts against the card's input modes
# + return - An `a2a:Error` if the card, `auth` or `publicUrl` differs from the
#            bindings already there, the path is taken, or the card service
#            cannot be mounted
isolated function addCardBinding(http:Listener httpListener, string interfaceScheme, AgentCard & readonly served,
        string protocolBinding, string mountPath, (http:ListenerAuthConfig[] & readonly)? auth,
        string? publicUrl, boolean validateInputModes) returns Error? {
    lock {
        foreach [http:Listener, CardRegistry, CardService] [existingListener, registry, _] in sharedCardStates {
            if existingListener === httpListener {
                return registry.add(served, protocolBinding, mountPath, auth, publicUrl, validateInputModes);
            }
        }
        CardRegistry registry = new;
        check registry.add(served, protocolBinding, mountPath, auth, publicUrl, validateInputModes);
        CardService cardService = new (registry, interfaceScheme);
        error? mounted = httpListener.attach(cardService, CARD_BASE_PATH);
        if mounted is error {
            return wrapTransportError(mounted);
        }
        sharedCardStates.push([httpListener, registry, cardService]);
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
    boolean released = false;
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
                    released = true;
                }
            }
            break;
        }
    }
    if released {
        // Nothing is published on it any more, so what the next listener leaves unset is its own.
        forgetSharedSettings(httpListener);
    }
}

# Forgets the settings recorded for an `http:Listener`.
#
# + httpListener - The listener nothing is published on any more
isolated function forgetSharedSettings(http:Listener httpListener) {
    lock {
        foreach int i in 0 ..< sharedListenerSettings.length() {
            if sharedListenerSettings[i][0] === httpListener {
                _ = sharedListenerSettings.remove(i);
                break;
            }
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
