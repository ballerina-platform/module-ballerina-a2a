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


// The card a listener serves for an attached service: where it comes from,
// which capabilities the service's operations imply, and the derivation that
// makes the served card say only what the agent really does.

import ballerina/http;

# The capabilities a service's operations imply.
type Capabilities record {|
    # Both streaming operations are defined
    boolean streaming;
    # All four push-notification configuration operations are defined
    boolean pushNotifications;
    # the `get extendedAgentCard` resource is defined
    boolean extendedAgentCard;
|};

# The `@a2a:ServiceConfig` a service declares, if it has one.
#
# + a2aService - The service being attached
# + return - Its configuration, or `()` when it carries no `@a2a:ServiceConfig`
isolated function serviceConfigurationOf(Service a2aService) returns ServiceConfiguration? {
    typedesc<any> serviceType = typeof a2aService;
    return serviceType.@ServiceConfig;
}

# Reads the capabilities a service's operations imply, and refuses a service
# that cannot be served as declared.
#
# The `post message:send` resource is required. The two streaming operations are one
# capability and the four push-notification operations another, because the
# card advertises each as a single flag: defining only part of a group would
# make the card claim something the agent cannot do.
#
# + binding - The attached service
# + return - The capabilities, or an `a2a:InternalError` naming what is missing
isolated function capabilitiesOf(OperationBinding binding) returns Capabilities|Error {
    if !binding.isDefined("handleSendMessage") {
        string msg = string `an a2a:Service must define ${binding.declarationOf("handleSendMessage")}`;
        return error InternalError(msg, message = msg);
    }
    boolean streaming = check wholeGroup(binding, "streaming", ["handleSendStreamingMessage", "handleSubscribeToTask"]);
    boolean push = check wholeGroup(binding, "push notifications", [
        "handleCreateTaskPushNotificationConfig", "handleGetTaskPushNotificationConfig",
        "handleListTaskPushNotificationConfigs", "handleDeleteTaskPushNotificationConfig"
    ]);
    return {streaming, pushNotifications: push, extendedAgentCard: binding.isDefined("handleGetExtendedAgentCard")};
}

# Whether a group of operations that must come together is defined, all or none.
#
# + binding - The attached service
# + capability - The capability the group provides, for the message
# + names - The operations of the group
# + return - `true` if all are defined, `false` if none are, an error if only some
isolated function wholeGroup(OperationBinding binding, string capability, string[] names) returns boolean|Error {
    string[] missing = names.filter(n => !binding.isDefined(n));
    if missing.length() == 0 {
        return true;
    }
    if missing.length() == names.length() {
        return false;
    }
    string msg = string `an a2a:Service that supports ${capability} must define all of ${resourcesOf(binding, names)}; `
        + string `missing ${resourcesOf(binding, missing)}`;
    return error InternalError(msg, message = msg);
}

# Names how a set of operations is declared, for an error message.
#
# + binding - The attached service
# + operations - Operation names such as `handleGetTask`
# + return - The declarations, e.g. `get tasks/*`, comma separated
isolated function resourcesOf(OperationBinding binding, string[] operations) returns string {
    string[] declarations = [];
    foreach string operation in operations {
        declarations.push(binding.declarationOf(operation));
    }
    return ", ".'join(...declarations);
}

# The agent card a service declares: the `@a2a:ServiceConfig` annotation, or
# the result of its `get agentCard` resource, but not both.
#
# + a2aService - The service being attached
# + binding - The attached service
# + return - The card as declared, or an `a2a:InternalError` if there is none,
#            two, or the `get agentCard` resource failed
isolated function agentCardOf(Service a2aService, OperationBinding binding) returns AgentCard|Error {
    ServiceConfiguration? config = serviceConfigurationOf(a2aService);
    boolean hasFunction = binding.isDefined("handleGetAgentCard");
    if config is ServiceConfiguration && hasFunction {
        string msg = string `an a2a:Service declares its agent card with @a2a:ServiceConfig or `
            + string `${binding.declarationOf("handleGetAgentCard")}, not both`;
        return error InternalError(msg, message = msg);
    }
    if config is ServiceConfiguration {
        return config.agentCard;
    }
    if hasFunction {
        return binding.getAgentCard();
    }
    string msg = "an a2a:Service needs an agent card: add @a2a:ServiceConfig {agentCard: ...} "
        + string `or define ${binding.declarationOf("handleGetAgentCard")}`;
    return error InternalError(msg, message = msg);
}

# Turns the card a service declared into the card that is served.
isolated class ServedCards {
    private final (http:ListenerAuthConfig[] & readonly)? auth;
    private final Capabilities & readonly capabilities;
    private final string protocolBinding;
    private final http:Listener httpListener;
    private final string interfaceScheme;
    private final string? publicUrl;
    private final string mountPath;

    # + auth - The listener's `auth`, from which security schemes are derived
    # + capabilities - What the service's operations imply
    # + protocolBinding - The binding the serving listener speaks
    # + httpListener - The `http:Listener` the card is published on, whose
    #                  interfaces the extended card lists too
    # + interfaceScheme - The scheme that listener serves
    # + publicUrl - The public URL in effect, if any, already normalised
    # + mountPath - The path the binding is mounted at
    isolated function init((http:ListenerAuthConfig[] & readonly)? auth, Capabilities capabilities,
            string protocolBinding, http:Listener httpListener, string interfaceScheme, string? publicUrl,
            string mountPath) {
        self.auth = auth;
        self.capabilities = capabilities.cloneReadOnly();
        self.protocolBinding = protocolBinding;
        self.httpListener = httpListener;
        self.interfaceScheme = interfaceScheme;
        self.publicUrl = publicUrl;
        self.mountPath = mountPath;
    }

    # The extended card to serve for a request, over either binding: every
    # interface the public card lists, at the address the request reached, so a
    # caller who fetched it over one binding still learns of the others.
    # Specification section 13.3 has clients replace their held card with the
    # extended one, so its interface URLs must be as usable as the public card's.
    #
    # When the request names no `Host` and no public URL is set, there is no
    # address to give, and the card keeps this binding's interface without one.
    #
    # + supplied - The extended card the service returned
    # + req - The request it is served in response to
    # + return - The card to serve
    isolated function extendedCardFor(AgentCard supplied, http:Request req) returns AgentCard {
        AgentCard card = self.extendedCard(supplied);
        string|http:HeaderNotFoundError hostHeader = req.getHeader("Host");
        string? publicUrl = self.publicUrl;
        if hostHeader !is string && publicUrl is () {
            return card;
        }
        string host = hostHeader is string ? hostHeader : "";
        AgentInterface[]? interfaces = sharedInterfaces(self.httpListener, self.interfaceScheme, host);
        if interfaces is AgentInterface[] && interfaces.length() > 0 {
            card.supportedInterfaces = interfaces;
            return card;
        }
        // Not on the card any more (the service is being detached): this binding's own interface.
        AgentInterface own = card.supportedInterfaces[0].clone();
        own.url = interfaceUrlAt(interfaceUrlFor(publicUrl, self.interfaceScheme, host), self.mountPath);
        card.supportedInterfaces = [own];
        return card;
    }

    # + supplied - The card the service declared
    # + return - The card to serve at the discovery path
    isolated function publicCard(AgentCard supplied) returns AgentCard {
        return deriveServedCard(withDerivedSecurity(supplied, self.auth), self.capabilities.extendedAgentCard,
                self.capabilities.streaming, self.capabilities.pushNotifications, self.protocolBinding);
    }

    # + supplied - The extended card the service returned
    # + return - The extended card to serve, which declares the extended card itself
    isolated function extendedCard(AgentCard supplied) returns AgentCard {
        return deriveServedCard(withDerivedSecurity(supplied, self.auth), true,
                self.capabilities.streaming, self.capabilities.pushNotifications, self.protocolBinding);
    }
}

# Derives the card the server actually publishes from the one the developer
# supplied.
#
# The developer gives identity, skills, and I/O modes. This forces the
# `supportedInterfaces` to a single v1.0 entry for the listener's binding,
# keeping a `tenant` declared on it (the listener fills in its URL, and adds one
# per attached binding) and sets the capability flags to
# what the service's operations provide, so a card never claims something the
# agent does not do, or does not accept.
#
# `extensions` is left exactly as the developer declared it, not derived --
# unlike the other three flags, this server has no way to know which
# extensions the developer's executor actually implements, so it cannot
# second-guess (or silently drop) that declaration the way it can for
# capabilities it fully owns.
#
# + supplied - The card the developer passed
# + extendedCardConfigured - Whether the service defines the `get extendedAgentCard` resource
# + streamingCapability - Whether the service defines the streaming operations
# + pushNotificationsCapability - Whether the service defines the push-notification operations
# + protocolBinding - The binding of the one interface the card starts with
# + return - The card to serve
isolated function deriveServedCard(AgentCard supplied, boolean extendedCardConfigured,
        boolean streamingCapability, boolean pushNotificationsCapability, string protocolBinding) returns AgentCard {
    // A mutable top level even when `supplied` is readonly:
    // `clone()` alone returns an immutable value unchanged.
    AgentCard card = {...supplied.clone()};
    AgentInterface derived = {url: "", protocolBinding, protocolVersion: A2A_PROTOCOL_VERSION};
    // A tenant the developer declared on this binding's interface is kept: it is the one requests may be routed under.
    string? tenant = declaredTenant(supplied, protocolBinding);
    if tenant is string && tenant != "" {
        derived.tenant = tenant;
    }
    card.supportedInterfaces = [derived];
    card.capabilities = {
        streaming: streamingCapability,
        pushNotifications: pushNotificationsCapability,
        extensions: supplied.capabilities.extensions,
        extendedAgentCard: extendedCardConfigured
    };
    return card;
}
