# SPDX-License-Identifier: GPL-2.0-only
"""Exercise SMC fallback reads on the VPC owner gate, including teardown."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


class SMCSensorGateTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_owner_gate_readiness_whitelist_and_fallbacks(self):
        base = (ROOT / 'ReYogaSMC/ReYogaVPC.cpp').read_text(encoding='utf-8')
        idea = (ROOT / 'ReYogaSMC/Platform/IdeaVPC.cpp').read_text(encoding='utf-8')
        smc = (ROOT / 'ReYogaSMC/SMC/IdeaSMC.cpp').read_text(encoding='utf-8')
        methods = '\n'.join(
            (
                function(base, 'bool ReYogaVPC::readSMCSensor('),
                function(idea, 'bool IdeaVPC::readSMCSensorGated('),
                function(smc, 'bool IdeaSMC::readWMISensor('),
            )
        )
        # All initialization and polling transport access must use this tested boundary.
        self.assertNotIn('wmig->', smc)
        self.assertNotIn('isStopping()', smc)
        fixture = r"""
#include <cassert>
#include <cstring>
using UInt8=unsigned char; using UInt32=unsigned; using IOReturn=int;
constexpr int kIOReturnSuccess=0, kIOReturnUnsupported=1, kIOReturnNotReady=2;
void *const kOSBooleanTrue=reinterpret_cast<void *>(1);
constexpr unsigned GAME_ZONE_WMI_GET_TMP_IR=1, GAME_ZONE_WMI_GET_FAN_NUM=7;
constexpr unsigned GAME_ZONE_WMI_GET_FAN_ONE=8, GAME_ZONE_WMI_GET_FAN_TWO=9;
constexpr unsigned GAME_ZONE_WMI_GET_FAN_MAX=10, GAME_ZONE_WMI_GET_TMP_CPU=18, GAME_ZONE_WMI_GET_TMP_GPU=19;
struct OSObject {};
struct Gate {
    OSObject *owner; bool active=false, fail=false; void (*before)(OSObject *)=nullptr;
    using Action=IOReturn (*)(OSObject *,void *,void *,void *,void *);
    IOReturn runAction(Action action,void *request) {
        if (fail) return kIOReturnNotReady;
        active=true; if(before)before(owner);
        const auto result=action(owner,request,nullptr,nullptr,nullptr); active=false; return result;
    }
};
struct WMI {
    Gate *gate; bool legacy=false; unsigned queries=0,fanCount=0;
    bool sample(UInt32 *value,UInt32 result) {assert(gate->active);++queries;*value=result;return true;}
    bool getGameZoneData(UInt8 code,UInt32 *value) {assert(gate->active);++queries;*value=code;return legacy;}
    bool getFanSpeed(unsigned fan,UInt32 *value) {return sample(value,2400+fan*100);}
    bool getOtherModeFanSpeed(unsigned fan,UInt32 *value) {return sample(value,2800+fan*100);}
    bool getCPUTemperature(UInt32 *value) {return sample(value,64);}
    bool getGPUTemperature(UInt32 *value) {return sample(value,55);}
};
struct ReYogaVPC:OSObject {
    Gate gate{this}; Gate *commandGate=&gate;
    bool inactive=false,stopping=false,firmwareAwake=true,safe=false;
    bool isInactive(){return inactive;}
    void *getProperty(const char *) {return safe?kOSBooleanTrue:nullptr;}
    virtual bool readSMCSensorGated(UInt8,UInt32 &) {return false;}
    bool readSMCSensor(UInt8,UInt32 &);
};
struct IdeaVPC:ReYogaVPC {
    WMI provider{&gate}; WMI *wmig=&provider;
    bool readSMCSensorGated(UInt8,UInt32 &) override;
};
struct IdeaSMC {
    ReYogaVPC *sensorProvider=nullptr;
    bool readWMISensor(UInt8,UInt32 &);
};
METHODS
int main() {
    IdeaVPC owner; IdeaSMC sensor; sensor.sensorProvider=&owner; UInt32 value=999;
    assert(sensor.readWMISensor(0xF0,value)&&value==2400);
    assert(sensor.readWMISensor(0xF1,value)&&value==2500);
    assert(sensor.readWMISensor(0xE0,value)&&value==64);
    assert(sensor.readWMISensor(0xE1,value)&&value==55);
    assert(sensor.readWMISensor(8,value)&&value==2800);
    assert(sensor.readWMISensor(9,value)&&value==2900);
    assert(sensor.readWMISensor(18,value)&&value==64);
    assert(sensor.readWMISensor(19,value)&&value==55);
    owner.provider.fanCount=3;
    assert(sensor.readWMISensor(7,value)&&value==3);
    owner.provider.fanCount=0;
    owner.provider.legacy=true;
    for (unsigned code : {1U,7U,8U,9U,10U,18U,19U})
        assert(sensor.readWMISensor(code,value)&&value==code);
    const unsigned queries=owner.provider.queries;
    for (unsigned code=0;code<256;++code) {
        if(code==1||code==7||code==8||code==9||code==10||code==18||code==19||code==0xE0||code==0xE1||code==0xF0||code==0xF1)continue;
        assert(!sensor.readWMISensor(code,value)&&value==0);
    }
    assert(owner.provider.queries==queries);
    for (unsigned state=0;state<5;++state) {
        owner.inactive=state==0;owner.stopping=state==1;owner.firmwareAwake=state!=2;owner.safe=state==3;owner.gate.fail=state==4;
        value=999;assert(!sensor.readWMISensor(0xF0,value)&&value==0);
    }
    owner.inactive=owner.stopping=owner.safe=owner.gate.fail=false;owner.firmwareAwake=true;
    owner.gate.before=[](OSObject *object){static_cast<ReYogaVPC *>(object)->stopping=true;};
    assert(!sensor.readWMISensor(0xF0,value)&&owner.provider.queries==queries);
    sensor.sensorProvider=nullptr;value=999;assert(!sensor.readWMISensor(0xF0,value)&&value==0);
}
""".replace('METHODS', methods).replace('#include <cstring>', '#include <cstring>\n#include <initializer_list>')
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'smc_gate.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = source.with_suffix('.exe')
            build = subprocess.run(
                [
                    shutil.which('g++') or shutil.which('clang++'),
                    '-std=c++14',
                    '-Wall',
                    '-Wextra',
                    '-Werror',
                    str(source),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_hp_sensor_reads_use_the_provider_gate(self):
        wmi = (ROOT / 'ReYogaSMC/WMI/DYWMI.cpp').read_text(encoding='utf-8')
        smc = (ROOT / 'ReYogaSMC/SMC/DYSMC.cpp').read_text(encoding='utf-8')
        query = function(wmi, 'bool DYWMI::getSensorInfo(')
        # The stop flag belongs to DYWMI's gate; DYSMC must not read it from its own timer.
        self.assertLess(query.index('commandGate->runAction('), query.index('self->stopping'))
        self.assertLess(query.index('self->stopping'), query.index('queryBlock('))
        self.assertNotIn('isStopping()', smc)
        refresh = function(smc, 'void DYSMC::updateECVendor(')
        missing = refresh.split('if (!wmis || wmis->isInactive()) {', 1)[1].split('return;', 1)[0]
        self.assertIn('UINT32_MAX', missing)

    def test_game_zone_fan_speed_follows_discovery(self):
        zone = (ROOT / 'ReYogaSMC/WMI/IdeaWMIGameZone.cpp').read_text(encoding='utf-8')
        speed = function(zone, 'bool IdeaWMIGameZone::getFanSpeed(')
        # A fan found through Game Zone 8/9 must keep reading there when method 7 fails.
        self.assertLess(speed.index('LENOVO_FAN_METHOD'), speed.index('gameZoneFanSpeed'))
        self.assertLess(speed.index('GAME_ZONE_WMI_GET_FAN_ONE'), speed.rindex('getOtherModeFanSpeed'))
        discovery = function(zone, 'void IdeaWMIGameZone::processWMI(')
        self.assertIn('gameZoneFanSpeed = false;', discovery)
        self.assertEqual(discovery.count('gameZoneFanSpeed = true;'), 2)

    def test_sleep_and_failed_polling_drop_cached_samples(self):
        smc = (ROOT / 'ReYogaSMC/ReYogaSMC.cpp').read_text(encoding='utf-8')
        power = function(smc, 'IOReturn ReYogaSMC::setPowerStateGated(')
        sleep, wake = power.split('} else {', 1)
        self.assertIn('invalidateSensors();', sleep)
        # Wake must not report polling as resumed when the timer could not be attached.
        self.assertLess(wake.index('addEventSource(poller) != kIOReturnSuccess'), wake.index('awake = true;'))
        self.assertIn('armPollingTimer(poller, POLLING_INTERVAL) != kIOReturnSuccess', wake)
        poll = function(smc, 'void ReYogaSMC::updateEC(')
        rearm = poll.split('armPollingTimer(poller, POLLING_INTERVAL) != kIOReturnSuccess', 1)[1]
        self.assertIn('invalidateSensors();', rearm)
        reset = function(smc, 'void ReYogaSMC::invalidateSensors(')
        self.assertIn('UINT32_MAX', reset)
