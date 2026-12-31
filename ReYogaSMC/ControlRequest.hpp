// SPDX-License-Identifier: GPL-2.0-only
#ifndef ReYogaControlRequest_hpp
#define ReYogaControlRequest_hpp

#include "common.h"
#include "ControlValidation.hpp"
#include <IOKit/IOReturn.h>

namespace ReYogaControl {
// Borrowed for the synchronous gated request; the result retains its values.
struct ControlEnvelope {
    OSString *property{nullptr};
    OSString *requestID{nullptr};
    OSObject *value{nullptr};
    // Thermal mode the value was chosen in; nullptr when the app did not send one.
    OSNumber *powerProfile{nullptr};
};

/* Decode the app control dictionary without retaining its members.
 * @param request Borrowed dictionary containing Property, RequestID, Value and optionally PowerProfile.
 * @param envelope Reset before validation; valid members borrow request's lifetime.
 * @return false for missing/wrongly typed fields or identifiers over 64 bytes.
 */
inline bool parseControlEnvelope(const OSDictionary *request, ControlEnvelope &envelope) {
    envelope = {};

    if (!request)
        return false;
    auto property = ReYogaProperty::get<OSString>(request, "Property");
    auto requestID = ReYogaProperty::get<OSString>(request, "RequestID");
    auto value = request->getObject("Value");

    if (!property || !requestID || !value ||
        !validControlEnvelopeLengths(property->getLength(), requestID->getLength()))
        return false;
    envelope.property = property;
    envelope.requestID = requestID;
    envelope.value = value;
    envelope.powerProfile = ReYogaProperty::get<OSNumber>(request, "PowerProfile");

    return true;
}

/* Build the result published for this request; caller releases the dictionary.
 * @param envelope Validated borrowed request identifiers and target value.
 * @param actual Borrowed readback, retained into the result when present. A dictionary is no control
 *               value and is left out; the previous result would otherwise be kept inside this one.
 * @param commandStatus Original transport/command result, preserved separately.
 * @param status Receives commandStatus, or IO error for absent/mismatched readback.
 * @return Owned dictionary, or nullptr if allocation/insertion fails. status still
 *         describes the command/readback; allocation failure is reported by caller.
 */
inline OSDictionary *makeControlResult(const ControlEnvelope &envelope, OSObject *actual, IOReturn commandStatus,
                                       IOReturn &status) {
    status = commandStatus;

    if (OSDynamicCast(OSDictionary, actual))
        actual = nullptr;

    if (status == kIOReturnSuccess && (!actual || !actual->isEqualTo(envelope.value)))
        status = kIOReturnIOError;
    OSDictionary *result = OSDictionary::withCapacity(12);

    if (!result)
        return nullptr;
    bool complete = result->setObject("RequestID", envelope.requestID) &&
                    result->setObject("Property", envelope.property) && result->setObject("Requested", envelope.value);

    if (actual)
        complete = result->setObject("Actual", actual) && complete;
    complete = ReYogaProperty::setNumber(result, "Status", status, 32) && complete;
    complete = ReYogaProperty::setNumber(result, "CommandStatus", commandStatus, 32) && complete;
    complete = ReYogaProperty::setBoolean(result, "ReadbackPending",
                                          commandStatus == kIOReturnSuccess && status != kIOReturnSuccess) &&
               complete;

    if (!complete) {
        result->release();

        return nullptr;
    }

    return result;
}
} // namespace ReYogaControl

#endif
