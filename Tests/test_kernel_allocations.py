# SPDX-License-Identifier: GPL-2.0-only
"""Fault-inject production WMI, ownership and notifier paths without kernel I/O."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


class KernelAllocationTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_allocation_pairing_notifier_and_init_ownership(self):
        wmi = (ROOT / 'ReYogaSMC/WMI.cpp').read_text()
        base = (ROOT / 'ReYogaSMC/ReYogaBaseService.cpp').read_text()
        smc = (ROOT / 'ReYogaSMC/ReYogaSMC.cpp').read_text()
        probe = function((ROOT / 'ReYogaSMC/ReYogaVPC.cpp').read_text(), 'void ReYogaVPC::probeWMI(')
        pair = (
            probe.split('DebugLog("WMI available at %s", dev->getName());', 1)[1].split('wmi->release();', 1)[0]
            + 'wmi->release();'
        )
        methods = '\n'.join(
            [
                function(wmi, signature)
                for signature in (
                    'void le_uuid_dec(',
                    'bool WMI::parseWDGEntry(',
                    'bool WMI::enableEvent(',
                    'bool WMI::getEventData(',
                )
            ]
        )
        methods += '\n' + '\n'.join(
            (
                function(base, 'void ReYogaBaseService::free('),
                function(smc, 'void ReYogaSMC::stop('),
                function(smc, 'void ReYogaSMC::invalidateSensors('),
                function(smc, 'bool ReYogaSMC::vsmcNotificationHandler('),
            )
        )
        fixture = r'''
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>
using UInt8=unsigned char; using UInt32=unsigned; using IOReturn=int; using uuid_t=unsigned char[16];
constexpr int kIOReturnSuccess=0,kIOReturnUnsupported=1;
#define AlwaysLog(...) do{}while(0)
#define DebugLog(...) do{}while(0)
#define DBGLOG(...) do{}while(0)
#define SYSLOG(...) do{}while(0)
#define OSDynamicCast(type,object) dynamic_cast<type*>(object)
#define OSSafeReleaseNULL(p) do{if(p){(p)->release();(p)=nullptr;}}while(0)
using std::atomic_exchange_explicit;using std::atomic_store_explicit;
using std::memory_order_acq_rel;using std::memory_order_release;
bool failDictionary=false,failNumber=false,failString=false;int live=0,acpiCalls=0,removed=0,baseFrees=0;
struct OSObject { unsigned refs=1;OSObject(){++live;}virtual ~OSObject(){--live;}void retain(){++refs;}void release(){if(!--refs)delete this;} };
using OSMetaClassBase=OSObject;
struct OSNumber:OSObject { static OSNumber *withNumber(unsigned,unsigned){return failNumber?nullptr:new OSNumber;} };
struct OSString:OSObject {};
struct OSDictionary:OSObject {
    std::map<std::string,OSObject*> values;
    static OSDictionary *withCapacity(unsigned){return failDictionary?nullptr:new OSDictionary;}
    bool setObject(const char *name,OSObject *p){assert(p);p->retain();if(values.count(name))values[name]->release();values[name]=p;return true;}
    ~OSDictionary(){for(auto &v:values)v.second->release();}
};
namespace ReYogaProperty {
bool setString(OSDictionary *d,const char *key,const char*){if(failString)return false;auto p=new OSString;bool ok=d->setObject(key,p);p->release();return ok;}
bool setNumber(OSDictionary *d,const char *key,unsigned,unsigned bits){auto p=OSNumber::withNumber(0,bits);if(!p)return false;bool ok=d->setObject(key,p);p->release();return ok;}
}
OSString *parseWMIFlags(UInt8){return failString?nullptr:new OSString;}
void uuid_unparse_lower(uuid_t,char *out){strcpy(out,"guid");}
constexpr unsigned ACPI_WMI_EVENT=8;
const char *kWMIGuid="guid",*kWMINotifyId="notify",*kWMIObjectId="object",*kWMIInstanceCount="count",*kWMIFlags="flags",*kWMIFlagsText="text",*ACPINotifyName="_WED";
struct WMI_DATA {uuid_t guid;union{char object_id[2];unsigned char notify_id;};unsigned char instance_count,flags;};
struct IOService:OSObject { int evaluateObject(const char*,OSObject**,OSObject **p,unsigned){assert(p[0]);++acpiCalls;return 0;}
int callPlatformFunction(const char*,bool,void*,void*,void*,void*){return 0;} };
struct WMI {
    OSDictionary data,events;OSDictionary *mData=&data,*mEvent=&events;IOService device;IOService *mDevice=&device;
    bool parseWDGEntry(WMI_DATA*);bool enableEvent(const char*,bool);bool getEventData(UInt32,OSObject**);
    bool executeMethod(const char*,OSObject**,OSObject **p,unsigned){assert(p[0]);++acpiCalls;return true;}
};
struct OrderedSet { bool fail=false;std::vector<OSObject*> values;
bool setObject(OSObject *p){if(fail)return false;p->retain();values.push_back(p);return true;}
void removeObject(OSObject *p){for(auto i=values.begin();i!=values.end();++i)if(*i==p){p->release();values.erase(i);break;}}
~OrderedSet(){for(auto p:values)p->release();} };
struct Pairing {OrderedSet services,providers;OrderedSet *WMICollection=&services,*WMIProvCollection=&providers;
void insert(OSObject *wmi,OSObject *dev){ PAIR } };
struct Base:OSObject {void free(){++baseFrees;}void stop(IOService*){} };
struct Resource:OSObject {void removeEventSource(Resource*){} };
struct ReYogaBaseService:Base {using super=Base;Resource *workLoop=nullptr,*commandGate=nullptr;
OSObject *_notificationServices=nullptr,*_deliverNotification=nullptr;void free();};
struct Notifier { void remove(){++removed;} };
struct Timer:OSObject {void cancelTimeout(){}void disable(){} };
struct Loop {void removeEventSource(Timer*){} };
struct Gate {OSObject *owner;template<class F>void runAction(F f){f(owner,nullptr,nullptr,nullptr,nullptr);} };
namespace VirtualSMCAPI {struct Plugin {};const char *SubmitPlugin="submit";}
struct ReYogaSMC:ReYogaBaseService {using super=ReYogaBaseService;bool awake=true,ready=true;
Notifier *vsmcNotifier=nullptr;Timer *poller=nullptr;Loop loop;Loop *workLoop=&loop;Gate gate{this};Gate *commandGate=&gate;
std::atomic<bool> pluginSubmitted{false};VirtualSMCAPI::Plugin vsmcPlugin;
std::atomic<UInt32> currentSensor[2]{{70},{45}};void invalidateSensors();
void terminate(){}void stop(IOService*);static bool vsmcNotificationHandler(void*,void*,IOService*,Notifier*);};
using IONotifier=Notifier;
METHODS
int main(){
    for(int failure=0;failure<4;++failure){
        int before=live;
        {WMI w;WMI_DATA b{};b.flags=ACPI_WMI_EVENT;failDictionary=failure==0;failString=failure==1;failNumber=failure==2;
        assert(w.parseWDGEntry(&b)==(failure==3));failDictionary=failString=failNumber=false;}
        assert(live==before);
    }
    {WMI w;failNumber=true;OSObject *output=reinterpret_cast<OSObject*>(1);int calls=acpiCalls;
     assert(!w.enableEvent("fixture",true));assert(!w.getEventData(1,&output));assert(output==nullptr&&calls==acpiCalls);
     failNumber=false;assert(w.enableEvent("fixture",true));assert(w.getEventData(1,&output));}
    for(int failure=0;failure<3;++failure){int before=live;{
        Pairing p;p.services.fail=failure==0;p.providers.fail=failure==1;auto dev=new OSObject;
        p.insert(new OSObject,dev);dev->release();
        assert(p.services.values.size()==p.providers.values.size());assert(p.services.values.size()==(failure==2?1:0));
    }assert(live==before);}
    {ReYogaBaseService b;b._notificationServices=new OSObject;b._deliverNotification=new OSObject;b.free();assert(!b._notificationServices&&!b._deliverNotification);}
    {auto smc=new ReYogaSMC;IOService provider;Notifier notifier;smc->poller=new Timer;smc->vsmcNotifier=&notifier;
     assert(ReYogaSMC::vsmcNotificationHandler(smc,nullptr,&provider,&notifier));
     assert(ReYogaSMC::vsmcNotificationHandler(smc,nullptr,&provider,&notifier));assert(smc->refs==2);
     smc->stop(&provider);assert(removed==1&&!smc->awake&&!smc->ready&&!smc->poller&&!smc->vsmcNotifier);
     // VirtualSMC keeps the submitted keys, so they must stop returning the last samples.
     for(auto &reading:smc->currentSensor)assert(reading==UINT32_MAX);
     smc->release();smc->release();}
    assert(live==0);
    unsigned char unaligned[17];for(unsigned i=0;i<17;++i)unaligned[i]=i;
    uuid_t decoded;le_uuid_dec(reinterpret_cast<uuid_t*>(unaligned+1),&decoded);
    assert(decoded[0]==4&&decoded[3]==1&&decoded[4]==6&&decoded[5]==5&&decoded[15]==16);
}
'''.replace('METHODS', methods).replace('PAIR', pair)
        self.run_fixture(fixture)

    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_gated_delivery_registry_policy_and_sensor_boundaries(self):
        kernel = ROOT / 'ReYogaSMC'
        methods = [
            ('ReYogaBaseService.cpp', 'void ReYogaBaseService::notificationHandlerGated('),
            ('ReYogaBaseService.cpp', 'bool ReYogaBaseService::notificationHandler('),
            ('ReYogaVPC.cpp', 'void ReYogaVPC::notifyClient('),
            ('ReYogaVPCProperties.cpp', 'IOReturn ReYogaVPC::setProperties('),
            ('KeyImplementations.cpp', 'SMC_RESULT atomicSpKey::readAccess('),
            ('KeyImplementations.cpp', 'SMC_RESULT atomicSpDeciKelvinKey::readAccess('),
            ('Platform/ThinkVPCFan.cpp', 'void ThinkVPC::updateFans('),
        ]
        implementation = '\n'.join(function((kernel / path).read_text(), signature) for path, signature in methods)
        fixture = (
            r"""
#include "ReYogaSMC/ControlValidation.hpp"
#include <atomic>
#include <cassert>
#include <cstdint>
#include <map>
#include <string>
using UInt8 = uint8_t;
using UInt32 = uint32_t;
using UInt64 = uint64_t;
using IOReturn = int;
using SMC_RESULT = int;
using std::memory_order_acquire;
enum { kIOReturnSuccess, kIOReturnNotReady, kIOReturnNotPermitted, kIOReturnBadArgument,
       kIOReturnNotAttached, kIOReturnUnderrun, kIOClientPrivilegeAdministrator };
enum { SmcSuccess, SmcNotReadable };
#define OSDynamicCast(type, value) dynamic_cast<type *>(value)
#define DebugLog(...) ((void)0)
constexpr bool kOSBooleanTrue = true;
constexpr auto fanSpeedPrompt = "FanSpeed";
constexpr auto fanControlPrompt = "FanControl";
constexpr auto DYTCPrompt = "DYTC";
constexpr auto DYTCPSCPrompt = "DYTCPSC";
constexpr auto ECLockPrompt = "ECLock";
constexpr auto readECPrompt = "ReadEC";
constexpr auto writeECPrompt = "WriteEC";
constexpr auto localePrompt = "KeyboardLocale";
constexpr auto batteryPrompt = "Battery";
constexpr auto mutePrompt = "Mute";
constexpr auto muteSupportPrompt = "MuteSupport";
constexpr auto beepPrompt = "Beep";
constexpr auto SSTPrompt = "SST";
constexpr auto LEDPrompt = "LED";
struct OSObject { virtual ~OSObject() = default; };
struct OSNumber : OSObject {};
struct OSBoolean : OSObject { bool getValue() { return true; } };
struct IOService : OSObject {};
struct IONotifier {};
struct Gate {
    OSObject *owner;
    bool inside = false;
    void (*before)(OSObject *) = nullptr;
    template<class F> int runAction(F run, void *a, void *b = nullptr) {
        if (before) before(owner);
        inside = true;
        int result = run(owner, a, b, nullptr, nullptr);
        inside = false;
        return result;
    }
};
struct Consumers {
    IOService *current = nullptr;
    void setObject(IOService *s) { current = s; }
    void removeObject(IOService *s) { assert(current == s); current = nullptr; }
};
struct ReYogaBaseService : IOService {
    Gate gate{this}, *commandGate = &gate;
    bool stopping = false;
    IONotifier *_publishNotify = nullptr, *_terminateNotify = nullptr;
    Consumers consumers, *_notificationServices = &consumers;
    void notificationHandlerGated(IOService *, bool);
    bool notificationHandler(void *, IOService *, IONotifier *);
};
bool admin = false;
int current_task() { return 1; }
struct IOUserClient {
    static int clientHasPrivilege(int, int) { return admin ? kIOReturnSuccess : kIOReturnNotPermitted; }
};
bool failTelemetry = false;
unsigned allocations = 0;
struct OSDictionary : OSObject {
    std::map<std::string, UInt64> values;
    static OSDictionary *withCapacity(int capacity) {
        ++allocations;
        if (failTelemetry && capacity == 3) return nullptr;
        return new OSDictionary;
    }
    OSObject *getObject(const char *key) {
        static OSNumber value;
        return values.count(key) ? &value : nullptr;
    }
    void setObject(const char *key, OSDictionary *item) {
        for (auto &p : item->values) values[std::string(key) + p.first] = p.second;
    }
    void release() { delete this; }
};
struct Endpoint {
    Gate *gate;
    int sends = 0;
    int sendNotification(UInt32, UInt32) { assert(gate->inside); ++sends; return 0; }
};
struct ReYogaVPC : ReYogaBaseService {
    Endpoint *client = nullptr;
    int writes = 0;
    bool safe = false;
    bool isInactive() { return false; }
    bool isFirmwareAwake() { return true; }
    bool getProperty(const char *) { return safe; }
    void setPropertiesGated(OSObject *) { assert(gate.inside); ++writes; }
    void notifyClient(UInt32, UInt32);
    IOReturn setProperties(OSObject *);
    IOReturn exportDriverLog(bool) { return kIOReturnSuccess; }
};
struct VirtualSMCAPI {
    static uint16_t encodeSp(int, double value) { assert(value > 0 && value < 128); return 0; }
};
struct Sensor {
    std::atomic<uint32_t> value{0}, *currentSensor = &value;
    uint16_t raw = 0, *data = &raw;
    int type = 0;
};
struct atomicSpKey : Sensor { int readAccess(); };
struct atomicSpDeciKelvinKey : Sensor { int readAccess(); };
void clock_get_uptime(UInt64 *time) { *time = 1000000; }
void absolutetime_to_nanoseconds(UInt64 time, UInt64 *out) { *out = time; }
namespace ReYogaProperty {
void setNumber(OSDictionary *dict, const char *key, UInt64 value, int) { dict->values[key] = value; }
}
struct ThinkVPC {
    bool failed = false;
    OSDictionary props, sample;
    static UInt64 uptimeMilliseconds() { return 1000; }
    bool getProperty(const char *) { return true; }
    void setProperty(const char *key, UInt32 rpm, int) { props.values[key] = rpm; }
    void setProperty(const char *, OSDictionary *d) { sample.values = d->values; }
    void removeProperty(const char *key) { props.values.erase(key); }
    int readThinkFanRPM(unsigned fan, UInt32 &rpm, UInt8 *control) {
        *control = 0x84;
        rpm = fan ? 0 : 2400;
        return failed && !fan ? kIOReturnUnderrun : kIOReturnSuccess;
    }
    void updateFans();
};
"""
            + implementation
            + r"""
int main() {
    ReYogaVPC device;
    IOService consumer;
    IONotifier publish, terminate;
    device.notificationHandler(&device._publishNotify, &consumer, &publish);
    assert(device.consumers.current == &consumer);
    device._publishNotify = &publish;
    device.notificationHandler(&device._terminateNotify, &consumer, &terminate);
    assert(!device.consumers.current);
    Endpoint peer{&device.gate};
    device.client = &peer;
    device.notifyClient(1, 0);
    device.gate.before = [](OSObject *owner) { static_cast<ReYogaVPC *>(owner)->client = nullptr; };
    device.notifyClient(2, 0);
    assert(peer.sends == 1);
    OSDictionary request;
    request.values["Update"] = 1;
    assert(device.setProperties(&request) == kIOReturnSuccess);
    request.values[fanSpeedPrompt] = 1;
    assert(device.setProperties(&request) == kIOReturnNotPermitted);
    admin = true;
    assert(device.setProperties(&request) == kIOReturnSuccess);
    device.safe = true;
    assert(device.setProperties(&request) == kIOReturnNotPermitted);
    device.safe = false;
    device.stopping = true;
    assert(device.setProperties(&request) == kIOReturnNotAttached);
    assert(device.writes == 2);
    atomicSpKey c;
    atomicSpDeciKelvinKey k;
    for (unsigned v : {127U, 128U, 130U, 149U, 150U, UINT32_MAX}) {
        c.value = v;
        assert(c.readAccess() == (v < 128 ? SmcSuccess : SmcNotReadable));
    }
    for (unsigned v : {2731U, 2732U, 4010U, 4011U, 4031U, 4231U}) {
        k.value = v;
        assert(k.readAccess() == (v > 2731 && v < 4011 ? SmcSuccess : SmcNotReadable));
    }
    ThinkVPC fans;
    fans.updateFans();
    assert(fans.sample.values.at("Fan1RPM") == 2400);
    fans.failed = true;
    fans.updateFans();
    assert(!fans.sample.values.count("Fan1RPM") && !fans.props.values.count("Fan1RPM"));
    assert(fans.sample.values.at("Fan1Control") == 0x84 && fans.sample.values.at("Fan2RPM") == 0);
    failTelemetry = true;
    allocations = 0;
    fans.failed = false;
    fans.updateFans();
    assert(allocations == 1 && fans.props.values.at("Fan1RPM") == 2400 && fans.props.values.at("Fan2RPM") == 0);
}
"""
        )
        self.run_fixture(fixture)

    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_intel_hid_and_hp_query_inputs(self):
        hid = (ROOT / 'ReYogaSMC/Platform/ReYogaHIDD.cpp').read_text(encoding='utf-8')
        # A failed allocation of a _DSM or method argument returns kIOReturnNoMemory before firmware is called.
        dsm = function(hid, 'IOReturn ReYogaHIDD::evaluateDSM(')
        self.assertIn('params[0] && params[1] && params[2] && params[3]', dsm)
        self.assertLess(dsm.index('kIOReturnNoMemory'), dsm.index('OSSafeReleaseNULL(params[0])'))
        self.assertNotIn('->release()', dsm)
        method = function(hid, 'IOReturn ReYogaHIDD::evaluateHIDD(')
        self.assertIn('arr && val && arr->setObject(val)', method)
        self.assertLess(method.index('if (!params[0])'), method.index('intel_hid_dsm_fn_to_method[index], &obj, params'))
        # The 4-byte input of a debug BIOS query is zero, never kernel stack contents.
        hp = function((ROOT / 'ReYogaSMC/Platform/DYVPC.cpp').read_text(encoding='utf-8'), 'void DYVPC::setPropertiesGated(')
        self.assertIn('UInt32 result = 0;', hp)

    def test_notification_right_transfer_and_teardown(self):
        source = (ROOT / 'ReYogaSMC/ReYogaSMCUserClient.cpp').read_text()
        methods = '\n'.join(
            function(source, signature)
            for signature in (
                'IOReturn ReYogaSMCUserClient::registerNotificationPort(',
                'IOReturn ReYogaSMCUserClient::registerPortGated(',
                'void ReYogaSMCUserClient::clearNotificationGated(',
                'IOReturn ReYogaSMCUserClient::closeGated(',
                'IOReturn ReYogaSMCUserClient::sendNotification(',
                'IOReturn ReYogaSMCUserClient::notifyGated(',
            )
        )
        fixture = r'''
#include <cassert>
#include <cstdint>
using UInt32 = uint32_t;
using IOReturn = int;
using io_user_reference_t = uint64_t;
struct Port { int rights = 1; int releases = 0; };
using mach_port_t = Port *;
using mach_msg_return_t = int;
constexpr int kIOReturnSuccess=0, kIOReturnBadArgument=1, kIOReturnNotAttached=2,
    kIOReturnNotOpen=3, kIOReturnPortExists=4, kIOReturnNotReady=5,
    kRYSMCNotificationType=0, MACH_MSG_TYPE_COPY_SEND=0, MACH_MSG_SUCCESS=0, MACH_SEND_TIMED_OUT=6;
#define IPC_PORT_VALID(p) ((p) != nullptr)
#define MACH_PORT_NULL nullptr
#define MACH_MSGH_BITS(a,b) 0
#define AlwaysLog(...) ((void)0)
namespace DriverLog { void write(const char *, ...) {} }
struct OSObject {};
struct Gate {
    bool inside=false, fail=false;
    int runAction(int (*action)(OSObject *,void *,void *,void *,void *),void *arg) {
        assert(!inside); if (fail) return kIOReturnNotAttached;
        inside=true; int result=action(nullptr,arg,nullptr,nullptr,nullptr); inside=false; return result;
    }
};
struct ReYogaSMCUserClient;
struct Provider {
    Gate *commandGate=nullptr; ReYogaSMCUserClient *client=nullptr;
    bool stopping=false, inactive=false, opened=true;
    bool isInactive(){return inactive;} bool isOpen(void *){return opened;}
    bool isFirmwareAwake() const { return true; }
    void restoreUserControls(){} void close(void *){opened=false;}
};
struct ReYogaSMCUserClient:OSObject {
    Provider *provider_=nullptr; bool inactive=false,stopping_=false,fanAuthorized_=false;
    mach_port_t notificationPort_=nullptr; uint64_t notificationRefCon_=0; const char *iname="test";
    bool isInactive(){return inactive;} const char *getName(){return "test";}
    void setProperty(const char *,bool){} void removeProperty(const char *){}
    static int releaseNotificationPort(Port *p){assert(p->rights>0);--p->rights;++p->releases;return 0;}
    struct NotificationRegistration { ReYogaSMCUserClient *client; mach_port_t port; UInt32 type; uint64_t refCon; };
    struct NotificationPayload { ReYogaSMCUserClient *client; UInt32 event,data; };
    int registerNotificationPort(mach_port_t,UInt32,io_user_reference_t);
    static int registerPortGated(OSObject *,void *,void *,void *,void *);
    void clearNotificationGated(); int closeGated(); int sendNotification(UInt32,UInt32);
    static int notifyGated(OSObject *,void *,void *,void *,void *);
};
struct SMCNotificationMessage {
    struct { int msgh_bits,msgh_size; Port *msgh_remote_port,*msgh_local_port; int msgh_id; } header;
    UInt32 event,data; uint64_t ref;
};
static int sends=0;
int mach_msg_send_from_kernel_proper(decltype(SMCNotificationMessage::header) *header,int) {
    assert(header->msgh_remote_port->rights==1); ++sends; return 0;
}
METHODS
// XNU ipc_kobject_server destroys incoming descriptors after a failed MIG reply.
int migRegister(ReYogaSMCUserClient &client,Port &port,UInt32 type=0) {
    int status=client.registerNotificationPort(&port,type,42);
    if(status!=0) ReYogaSMCUserClient::releaseNotificationPort(&port);
    return status;
}
int main() {
    Gate gate; Provider provider; provider.commandGate=&gate;
    ReYogaSMCUserClient client; client.provider_=&provider;
    for(int error=0;error<7;++error) {
        Port port;
        client.inactive=error==0; provider.opened=error!=1; provider.stopping=error==2;
        client.stopping_=error==3; provider.inactive=error==4; gate.fail=error==5;
        assert(migRegister(client,port,error==6?1:0)!=0);
        assert(port.rights==0 && port.releases==1 && !client.notificationPort_ && !provider.client);
    }
    client.inactive=false; client.stopping_=false; provider.inactive=false;
    provider.stopping=false; provider.opened=true; gate.fail=false;
    for(int iteration=0;iteration<100;++iteration) {
        provider.opened=true; Port first,second;
        assert(migRegister(client,first)==0 && first.rights==1 && first.releases==0);
        assert(client.sendNotification(1,2)==0 && sends==iteration+1);
        assert(migRegister(client,second)==kIOReturnPortExists && second.rights==0);
        assert(first.rights==1 && provider.client==&client);
        client.fanAuthorized_=true; client.closeGated(); client.closeGated();
        assert(!client.fanAuthorized_ && !provider.client && !client.notificationPort_);
        assert(first.rights==0 && first.releases==1 && second.releases==1);
        assert(client.sendNotification(1,2)==kIOReturnNotReady);
    }
    Port detached; client.provider_=nullptr;
    assert(migRegister(client,detached)==kIOReturnNotAttached && detached.releases==1);
    client.clearNotificationGated();
    assert(client.registerNotificationPort(nullptr,0,0)==kIOReturnBadArgument);
}
'''.replace('METHODS', methods)
        self.run_fixture(fixture)

    def run_fixture(self, fixture):
        with tempfile.TemporaryDirectory() as directory:
            cpp = pathlib.Path(directory) / 'kernel.cpp'
            cpp.write_text(fixture)
            executable = cpp.with_suffix('.exe')
            sanitizers = ['-fsanitize=address,undefined', '-fno-omit-frame-pointer'] if sys.platform != 'win32' else []
            build = subprocess.run(
                [
                    shutil.which('g++') or shutil.which('clang++'),
                    '-std=c++14',
                    *sanitizers,
                    '-I',
                    str(ROOT),
                    str(cpp),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
