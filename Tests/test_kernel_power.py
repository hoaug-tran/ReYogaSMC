# SPDX-License-Identifier: GPL-2.0-only
"""Exercise firmware power admission before any userclient dispatch."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('clang++') or shutil.which('g++'), 'C++ compiler required')
class KernelPowerTests(unittest.TestCase):
    def test_power_transitions_and_userclient_admission(self):
        vpc = (ROOT / 'ReYogaSMC/ReYogaVPC.cpp').read_text(encoding='utf-8')
        client = (ROOT / 'ReYogaSMC/ReYogaSMCUserClient.cpp').read_text(encoding='utf-8')
        properties = (ROOT / 'ReYogaSMC/ReYogaVPCProperties.cpp').read_text(encoding='utf-8')
        methods = '\n'.join(
            [
                function(vpc, 'IOReturn ReYogaVPC::setBacklightPowerState('),
                function(client, 'IOReturn ReYogaSMCUserClient::dispatchGated('),
                function(properties, 'IOReturn ReYogaVPC::setProperties('),
            ]
        )
        fixture = r'''#include <cassert>
#include <cstdint>
#include <map>
#include <string>
using IOReturn=int; using UInt32=unsigned;
constexpr int kIOPMAckImplied=0, kIOReturnSuccess=0, kIOReturnInvalid=-1,
    kIOReturnNotAttached=-2, kIOReturnBadArgument=-3, kIOReturnNotReady=-4, kIOReturnNotPermitted=-5;
constexpr unsigned kRYSMCUCOpen=0, kRYSMCUCClose=1, kRYSMCUCNumMethods=8;
constexpr int kSecondScale=1;
#define BIT(n) (1U << (n))
void *kOSBooleanTrue=reinterpret_cast<void*>(1);
struct OSObject { virtual ~OSObject()=default; };
struct OSNumber:OSObject {};
struct OSBoolean:OSObject { bool getValue(){return true;} };
struct OSDictionary:OSObject {
    std::map<std::string,OSObject*> entries;
    OSObject *getObject(const char *key){auto i=entries.find(key);return i==entries.end()?nullptr:i->second;}
};
#define OSDynamicCast(type,value) dynamic_cast<type*>(value)
constexpr int kIOClientPrivilegeAdministrator=1;
bool administrator=false;
void *current_task(){return nullptr;}
const char *fanSpeedPrompt="FanSpeed", *fanControlPrompt="FanControl", *DYTCPrompt="DYTC", *DYTCPSCPrompt="DYTCPSC",
    *ECLockPrompt="ECLock", *readECPrompt="ReadEC", *writeECPrompt="WriteEC", *localePrompt="KeyboardLocale",
    *batteryPrompt="Battery", *mutePrompt="Mute", *muteSupportPrompt="MuteSupport", *beepPrompt="Beep",
    *SSTPrompt="SST", *LEDPrompt="LED";
struct Gate {
    OSObject *owner=nullptr;
    template<class Action> int runAction(Action action,void *value){return action(owner,value,nullptr,nullptr,nullptr);}
};
struct IOService:OSObject {
    IOReturn setPowerState(unsigned long,IOService *device){return device==this ? 0 : -1;}
};
struct Timer {void cancelTimeout(){};void setTimeout(unsigned,int){};};
struct ReYogaVPC:IOService {
    using super=IOService;
    bool stopping=false,inactive=false,safe=false,firmwareAwake=true,backlightCap=false,backlightAutomaticOff=false;
    bool standalone=false; int wakeRestores=0;
    Gate gate; Gate *commandGate=&gate; int propertyCalls=0,logExports=0;
    ReYogaVPC(){gate.owner=this;}
    IOReturn setProperties(OSObject*);
    void setPropertiesGated(OSObject*){++propertyCalls;}
    IOReturn exportDriverLog(bool){++logExports;return kIOReturnSuccess;}
    enum : unsigned { kAutoBacklightSleep=1U<<0, kAutoBacklightConvertible=1U<<1, kAutoBacklightSST=1U<<2,
                      kAutoBacklightMuteLED=1U<<3, kAutoBacklightMicMuteLED=1U<<4 };
    unsigned automaticBacklightMode=0,backlightTimeout=0,backlightLevel=1,backlightLevelSaved=1;
    Timer *backlightPoller=nullptr;
    bool isInactive(){return inactive;}
    bool isFirmwareAwake()const{return firmwareAwake;}
    bool isStandaloneVPC()const{return standalone;}
    bool restoreThermalOnWake(){++wakeRestores;return true;}
    void *getProperty(const char*){return safe?kOSBooleanTrue:nullptr;}
    void updateBacklight(){} bool setBacklight(unsigned){return true;}
    IOReturn setBacklightPowerState(unsigned long,IOService*);
};
struct IOExternalMethodArguments {};
struct IOUserClient:OSObject {
    int dispatched=0;bool inactive=false;
    bool isInactive(){return inactive;}
    static int clientHasPrivilege(void*,int){return administrator?kIOReturnSuccess:kIOReturnNotPermitted;}
    int externalMethod(unsigned,IOExternalMethodArguments*,int*,OSObject*,void*){++dispatched;return 42;}
};
struct ReYogaSMCUserClient:IOUserClient {
    bool stopping_=false;ReYogaVPC *provider_=nullptr;
    struct MethodCall{ReYogaSMCUserClient *client;unsigned selector;IOExternalMethodArguments *arguments;};
    static int kMethods[8];
    static IOReturn dispatchGated(OSObject*,void*,void*,void*,void*);
};
int ReYogaSMCUserClient::kMethods[8]={};
METHODS
int main(){
    ReYogaVPC provider;IOService wrong;
    assert(provider.setBacklightPowerState(0,&wrong)==kIOReturnInvalid && provider.isFirmwareAwake());
    assert(provider.setBacklightPowerState(0,&provider)==0 && !provider.isFirmwareAwake());
    ReYogaSMCUserClient client;client.provider_=&provider;
    ReYogaSMCUserClient::MethodCall request{&client,0,nullptr};
    for(unsigned selector=0;selector<8;++selector){
        request.selector=selector;
        assert(client.dispatchGated(nullptr,&request,nullptr,nullptr,nullptr)==(selector<2?42:kIOReturnNotReady));
    }
    assert(client.dispatched==2);
    assert(provider.setBacklightPowerState(1,&provider)==0 && provider.isFirmwareAwake());
    request.selector=5;assert(client.dispatchGated(nullptr,&request,nullptr,nullptr,nullptr)==42);
    provider.safe=true;assert(client.dispatchGated(nullptr,&request,nullptr,nullptr,nullptr)==kIOReturnNotPermitted);
    provider.safe=false;provider.stopping=true;
    assert(client.dispatchGated(nullptr,&request,nullptr,nullptr,nullptr)==kIOReturnNotAttached);
    provider.stopping=false;
    OSDictionary properties;OSObject enabled;OSNumber raw;
    for(const char *key:{"FanSpeed","FanControl","ReadECOffset","ReadECName","ECLock","ReadEC","WriteEC","BIOSQuery","SCPF","KeyboardLocale","ClearSTP","ClearCQL","RestoreThermalOnWake","DYTCPSC","Battery","setCMstart","setCMstop","setCMInhibitCharge","setCMForceDischarge","setCMPeakShiftState","GHSL","Mute","MuteSupport","Beep","SST","LED","DYTC"}){
        properties.entries.clear();properties.entries[key]=std::string(key)=="DYTC"?static_cast<OSObject*>(&raw):&enabled;
        administrator=false;const int calls=provider.propertyCalls;
        assert(provider.setProperties(&properties)==kIOReturnNotPermitted && provider.propertyCalls==calls);
        administrator=true;assert(provider.setProperties(&properties)==0 && provider.propertyCalls==calls+1);
    }
    administrator=false;properties.entries.clear();properties.entries["ControlRequest"]=&enabled;
    assert(provider.setProperties(&properties)==0);
    properties.entries.clear();properties.entries["DYTC"]=&enabled;
    assert(provider.setProperties(&properties)==0);
    provider.firmwareAwake=false;assert(provider.setProperties(&properties)==kIOReturnNotReady);
    OSBoolean exportLog;const int calls=provider.propertyCalls;
    properties.entries.clear();properties.entries["ExportDriverLog"]=&exportLog;
    provider.safe=true;
    assert(provider.setProperties(&properties)==0 && provider.logExports==1 && provider.propertyCalls==calls);
    provider.safe=false;
    provider.firmwareAwake=true;
    request.selector=8;
    assert(client.dispatchGated(nullptr,&request,nullptr,nullptr,nullptr)==kIOReturnBadArgument);
}
'''.replace('METHODS', methods)
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory)
            (path / 'main.cpp').write_text(fixture, encoding='utf-8')
            executable = path / ('power.exe' if sys.platform == 'win32' else 'power')
            compiler = shutil.which('g++') or shutil.which('clang++')
            flags = (
                ['-fsanitize=address,undefined', '-fno-omit-frame-pointer']
                if sys.platform in ('darwin', 'linux')
                else []
            )
            build = subprocess.run(
                [compiler, '-std=c++14', '-Wall', '-Werror', *flags, str(path / 'main.cpp'), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
