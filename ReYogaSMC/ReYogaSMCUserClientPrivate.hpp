// SPDX-License-Identifier: GPL-2.0-only
// Kernel-only user-client declaration.
// Original work: Copyright (c) 2020 Zhen.
#ifndef REYOGA_SMC_USER_CLIENT_PRIVATE_HPP
#define REYOGA_SMC_USER_CLIENT_PRIVATE_HPP

#include "ReYogaSMCUserClient.h"
#include <IOKit/IOUserClient.h>

class ReYogaVPC;

/* Validates user-client requests before dispatch through the provider command gate.
 * Notification registration owns its Mach send right only after successful transfer.
 * Client close, provider stop and retained notification callbacks share one lifetime.
 */
class ReYogaSMCUserClient final : public IOUserClient {
    using super = IOUserClient;
    OSDeclareDefaultStructors(ReYogaSMCUserClient)

public:
    /* Capture task/audit-token identity and administrator status; never infer
     * fan authorization from administrator status alone.
     */
    bool initWithTask(task_t owningTask, void *securityToken, UInt32 type,
                      OSDictionary *properties) APPLE_KEXT_OVERRIDE;

    /* Require ReYogaVPC provider and retain it until free(), including close. */
    bool start(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Close gated client state before IOUserClient stop. */
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Release retained provider after callbacks/registration are torn down. */
    void free() APPLE_KEXT_OVERRIDE;

    /* Validate selector/arguments, enter provider gate, then use fixed ABI table.
     * Reject stopping, safe-mode and sleeping hardware operations at execution.
     * @param selector Public ABI method index from ReYogaSMCUserClient.h.
     * @param arguments Borrowed input/output envelope; sizes are checked by the fixed dispatch table.
     * @param dispatch Ignored; callers cannot replace the driver's dispatch table.
     * @param target Ignored; the retained provider and this client determine dispatch ownership.
     * @param reference Ignored; no caller-supplied context reaches a firmware operation.
     * @return IOKit argument, authorization, lifecycle or selected-operation status.
     */
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *arguments,
                            IOExternalMethodDispatch *dispatch = nullptr, OSObject *target = nullptr,
                            void *reference = nullptr) APPLE_KEXT_OVERRIDE;

    /* Register sole notification type and opaque refCon under provider gate.
     * Successful registration owns transferred send right; failure leaves caller's.
     * @param port Valid Mach send right supplied by IOConnectSetNotificationPort; null is rejected.
     * @param type Must be kRYSMCNotificationType; other registration types are rejected.
     * @param refCon Opaque user registration context echoed in notifications, never dereferenced here.
     * @return IOKit validation/lifecycle/open-state status; an existing registration is rejected.
     */
    IOReturn registerNotificationPort(mach_port_t port, UInt32 type, io_user_reference_t refCon) APPLE_KEXT_OVERRIDE;

    /* Gate close, clear notification right and release exclusive provider open. */
    IOReturn clientClose() APPLE_KEXT_OVERRIDE;

    /* Use the same gated teardown as explicit close; tolerate missing provider. */
    IOReturn clientDied() APPLE_KEXT_OVERRIDE;

    /* Deliver one event through the current registration; enters the provider gate internally.
     * @param event Firmware/vendor event ID from the shared event contract.
     * @param data Event-specific 32-bit payload, zero when no extra data is supplied.
     * @return IOKit provider/registration or Mach-send status; a stale client cannot send.
     */
    IOReturn sendNotification(UInt32 event, UInt32 data = 0);

private:
    const char *iname{"UserClient"};

    // Synchronous runAction contexts borrow arguments/client for the call only.
    struct MethodCall {
        ReYogaSMCUserClient *client;
        uint32_t selector;
        IOExternalMethodArguments *arguments;
    };

    struct NotificationRegistration {
        ReYogaSMCUserClient *client;
        mach_port_t port;
        UInt32 type;
        uint64_t refCon;
    };

    struct NotificationPayload {
        ReYogaSMCUserClient *client;
        UInt32 event;
        UInt32 data;
    };

    // Fixed selector/count/size validation table matching ReYogaSMCUserClient.h.
    static IOExternalMethodDispatch kMethods[kRYSMCUCNumMethods];

    /* Recheck provider lifecycle/readiness and dispatch validated ABI selector. */
    static IOReturn dispatchGated(OSObject *owner, void *arg0, void *arg1, void *arg2, void *arg3);

    /* runAction adapter for closeGated; owner/unused arguments are not retained. */
    static IOReturn closeGatedAction(OSObject *owner, void *arg0, void *arg1, void *arg2, void *arg3);

    /* Validate/replace port registration while provider gate owns notification state. */
    static IOReturn registerPortGated(OSObject *owner, void *arg0, void *arg1, void *arg2, void *arg3);

    /* Send one bounded Mach notification using current gate-owned registration. */
    static IOReturn notifyGated(OSObject *owner, void *arg0, void *arg1, void *arg2, void *arg3);

    /* ABI adapter: acquire exclusive provider session; no scalar/structure payload. */
    static IOReturn methodOpen(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /* ABI adapter: close exclusive session and clear client authorization/port. */
    static IOReturn methodClose(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /* Administrator-only bounded EC read; failed calls report zero output bytes. */
    static IOReturn methodReadEC(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /* Reserved ABI selector; always unsupported, including for administrators. */
    static IOReturn methodWriteEC(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /* Reserved ABI selector; no verified method allowlist, always unsupported. */
    static IOReturn methodReadECName(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /* ABI adapter for direct fan query/control; successful reply is exactly 3 bytes. */
    static IOReturn methodThinkFan(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /* ABI adapter for lease/watchdog fan control; never exposes raw EC writes. */
    static IOReturn methodThinkFanCurve(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /* Root broker validates peer audit token before granting only fan operations. */
    static IOReturn methodAuthorizeThinkFan(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    // All methods below require the provider's command gate to be held.
    /* Require active provider and exclusive open; caller already holds provider gate. */
    IOReturn openGated();

    /* Idempotently stop client work, revoke fan authorization and clear registration. */
    IOReturn closeGated();

    /* Read a bounded EC span for an open administrator client under the provider gate.
     * @param offset First byte address in the legacy 256-byte EC space.
     * @param output Required caller-owned buffer with capacity supplied through outputSize.
     * @param outputSize Required nonzero span/capacity in bytes; this helper leaves it unchanged.
     *                   The external-method adapter exposes zero bytes when this helper fails.
     * @return Validation/provider status; caller exposes bytes only on success.
     */
    IOReturn readECGated(UInt64 offset, UInt8 *output, IOByteCount *outputSize);

    // Direct transactions differ from watchdog lease renewal, not authorization.
    enum class FanRequestMode {
        Direct,
        Watchdog
    };

    /* Require an open session and bounded fan/command; mutations require administrator or broker authorization.
     * Output capacity is fixed by ABI table; execution checks run under provider gate.
     * @param fan Zero-based fan index, validated before narrowing to the backend type.
     * @param request Query sentinel or permitted fan command, not an arbitrary EC address.
     * @param output Required three-byte RPM/control buffer, exposed only on success.
     * @param mode Direct transaction or driver-watchdog lease operation; authorization is shared.
     * @return IOKit session, authorization, argument, lifecycle or backend status.
     */
    IOReturn thinkFanGated(UInt64 fan, UInt64 request, UInt8 *output, FanRequestMode mode);

    /* Release owned Mach send right and reset registration context under gate. */
    void clearNotificationGated();

    // Provider is explicitly retained from start() to free().
    ReYogaVPC *provider_{nullptr};

    // Access to these fields is serialized through provider_->commandGate.
    mach_port_t notificationPort_{MACH_PORT_NULL};
    uint64_t notificationRefCon_{0};
    bool stopping_{false};

    // Snapshot of owning task authorization at user-client creation.
    bool administrator_{false};
    uint32_t ownerAuditToken_[kRYSMCAuditTokenWords]{};
    bool ownerAuditTokenValid_{false};
    bool fanAuthorized_{false}; // Only the fan API; never grants raw EC access.
};

#endif // REYOGA_SMC_USER_CLIENT_PRIVATE_HPP
