# SPDX-License-Identifier: GPL-2.0-only
"""Execute production IdeaVPC KBLC/AlwaysOnUSB and IdeaWMI OtherMode/SuperHotkey contracts."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import function, game_zone_constants, kernel_sources
except ImportError:
    from source_tools import function, game_zone_constants, kernel_sources

ROOT = pathlib.Path(__file__).resolve().parents[1]


class LenovoContractsTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_kblc_and_always_on_usb_bit15(self):
        production = kernel_sources('IdeaVPC')
        update_kbd = function(production, 'bool IdeaVPC::updateKeyboard(')
        set_bl = function(production, 'bool IdeaVPC::setBacklight(')
        set_usb = function(production, 'bool IdeaVPC::setAlwaysOnUSBState(')

        harness = f'''
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <vector>

using UInt8 = uint8_t;
using UInt32 = uint32_t;
using UInt64 = uint64_t;
using IOReturn = int;
constexpr IOReturn kIOReturnSuccess = 0;
constexpr IOReturn kIOReturnError = -1;
#define BIT(n) (1U << (n))
#define AlwaysLog(...) ((void)0)
#define DebugLog(...) ((void)0)

enum {{
    HA_BACKLIGHT_BIT = 5,
    HA_AOUSB_BIT = 7,
    HA_FNLOCK_BIT = 10,
    HA_AOUSBBAT_BIT = 15,
    HACMD_BACKLIGHT_ON = 8,
    HACMD_BACKLIGHT_OFF = 9,
    HACMD_AOUSB_ON = 10,
    HACMD_AOUSB_OFF = 11,
    HACMD_AOUSBBAT_OFF = 18,
    HACMD_AOUSBBAT_ON = 19,
    KBD_BL_TRISTATE = 2,
    KBD_BL_TRISTATE_AUTO = 3,
    KBD_BL_COMMAND_GET = 0x2,
    KBD_BL_COMMAND_SET = 0x3,
}};

struct VPCStub {{
    UInt32 halsValue{{0}};
    IOReturn evaluateInteger(const char *, UInt32 *out) {{
        *out = halsValue;
        return kIOReturnSuccess;
    }}
}};

struct IdeaVPC {{
    VPCStub stub;
    VPCStub *vpc = &stub;
    bool FnlockCap{{false}}, backlightCap{{false}}, alwaysOnUSBCap{{false}}, alwaysOnUSBBatCap{{false}};
    bool FnlockMode{{false}}, alwaysOnUSBMode{{false}};
    UInt32 backlightLevel{{0}}, alwaysOnUSBState{{0}};
    UInt8 kbdBacklightType{{0}};
    UInt32 kblcGetReturn{{1}};
    std::vector<UInt32> kblcCalls;
    std::vector<UInt32> salsCalls;
    std::map<std::string, UInt32> props;

    static constexpr const char *getKeyboardMode = "HALS";
    static constexpr const char *setKeyboardMode = "SALS";
    static constexpr const char *kbdBacklightControl = "KBLC";
    static constexpr const char *backlightPrompt = "BacklightLevel";
    static constexpr const char *FnKeyPrompt = "FnlockMode";
    static constexpr const char *alwaysOnUSBPrompt = "AlwaysOnUSB";
    static constexpr const char *alwaysOnUSBStatePrompt = "AlwaysOnUSBState";
    static constexpr const char *updateFailure = "";
    static constexpr const char *updateSuccess = "";
    static constexpr const char *toggleError = "";
    static constexpr const char *toggleSuccess = "";

    IOReturn evaluateIntegerParam(const char *method, UInt32 *out, UInt32 param) {{
        if (!strcmp(method, "KBLC")) {{
            kblcCalls.push_back(param);
            if ((param & 0xFU) == KBD_BL_COMMAND_GET && out)
                *out = kblcGetReturn;
            else if (out)
                *out = 1;
            return kIOReturnSuccess;
        }}
        if (!strcmp(method, "SALS")) {{
            salsCalls.push_back(param);
            if (param == HACMD_AOUSB_ON) stub.halsValue |= BIT(HA_AOUSB_BIT);
            if (param == HACMD_AOUSB_OFF) stub.halsValue &= ~BIT(HA_AOUSB_BIT);
            if (param == HACMD_AOUSBBAT_ON) stub.halsValue |= BIT(HA_AOUSBBAT_BIT);
            if (param == HACMD_AOUSBBAT_OFF) stub.halsValue &= ~BIT(HA_AOUSBBAT_BIT);
            if (out) *out = 0;
            return kIOReturnSuccess;
        }}
        return kIOReturnError;
    }}
    void setProperty(const char *key, UInt32 value, unsigned) {{ props[key] = value; }}
    void setProperty(const char *key, bool value) {{ props[key] = value ? 1U : 0U; }}
    void removeProperty(const char *key) {{ props.erase(key); }}

    bool updateKeyboard(bool fromKeyboardEvent);
    bool setBacklight(UInt32 level);
    bool setAlwaysOnUSBState(UInt32 state);
}};

{update_kbd}
{set_bl}
{set_usb}

int main() {{
    // 1. Always-On USB bit 15 (HA_AOUSBBAT_BIT) + HA_AOUSBBAT_CAP gating
    IdeaVPC usb;
    usb.alwaysOnUSBCap = true;
    usb.alwaysOnUSBBatCap = false;
    assert(!usb.setAlwaysOnUSBState(2));
    assert(usb.salsCalls.empty());
    assert(usb.setAlwaysOnUSBState(1) && usb.alwaysOnUSBState == 1);
    assert(usb.salsCalls.size() == 1 && usb.salsCalls[0] == HACMD_AOUSB_ON);

    usb.alwaysOnUSBBatCap = true;
    usb.salsCalls.clear();
    assert(usb.setAlwaysOnUSBState(2) && usb.alwaysOnUSBState == 2);
    assert(usb.salsCalls.size() == 2 && usb.salsCalls[0] == HACMD_AOUSB_ON && usb.salsCalls[1] == HACMD_AOUSBBAT_ON);
    // Bit 23 alone (old byte-swapped offset bug) must NOT report AC+battery.
    usb.stub.halsValue = BIT(HA_AOUSB_BIT) | BIT(23);
    assert(usb.updateKeyboard(false) && usb.alwaysOnUSBState == 1);
    // Bit 15 sets state 2.
    usb.stub.halsValue = BIT(HA_AOUSB_BIT) | BIT(HA_AOUSBBAT_BIT);
    assert(usb.updateKeyboard(false) && usb.alwaysOnUSBState == 2);
    assert(usb.setAlwaysOnUSBState(0) && usb.alwaysOnUSBState == 0);

    // 2. KBLC 3-level keyboard backlight (tristate and tristate+auto)
    IdeaVPC kbl;
    kbl.backlightCap = true;
    kbl.kbdBacklightType = KBD_BL_TRISTATE_AUTO;
    kbl.kblcGetReturn = (2U << 1) | 1U;
    assert(kbl.updateKeyboard(false) && kbl.backlightLevel == 2 && kbl.props["BacklightLevel"] == 2);
    assert(kbl.kblcCalls.back() == ((KBD_BL_TRISTATE_AUTO << 4) | KBD_BL_COMMAND_GET));
    // Auto value (3) reports as 0 (off)
    kbl.kblcGetReturn = (3U << 1) | 1U;
    assert(kbl.updateKeyboard(false) && kbl.backlightLevel == 0);
    // Missing bit-0 validity flag must fail instead of fabricating level 0.
    kbl.kblcGetReturn = 0U;
    assert(!kbl.updateKeyboard(false));
    // Invalid level (> 3) must fail and remove BacklightLevel instead of keeping stale value.
    kbl.kblcGetReturn = (2U << 1) | 1U;
    assert(kbl.updateKeyboard(false) && kbl.props.count("BacklightLevel") == 1);
    kbl.kblcGetReturn = (4U << 1) | 1U;
    assert(!kbl.updateKeyboard(false) && kbl.props.count("BacklightLevel") == 0);
    // Set level 1 encodes ((level << 16) | (type << 4) | SET)
    assert(kbl.setBacklight(1) && kbl.backlightLevel == 1 && kbl.props["BacklightLevel"] == 1);
    assert(kbl.kblcCalls.back() == ((1U << 16) | (KBD_BL_TRISTATE_AUTO << 4) | KBD_BL_COMMAND_SET));
    assert(!kbl.setBacklight(3));
    return 0;
}}
'''
        compiler = shutil.which('g++') or shutil.which('clang++')
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            src = folder / 'kblc_usb_test.cpp'
            exe = folder / 'kblc_usb_test.exe'
            src.write_text(harness, encoding='utf-8')
            abi = ['-mno-ms-bitfields'] if sys.platform == 'win32' else []
            build = subprocess.run(
                [compiler, *abi, '-std=c++14', '-Wall', '-Wextra', '-Werror', str(src), '-o', str(exe)],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_other_mode_capdata00_and_super_hotkey_wmi(self):
        wmi_src = (ROOT / 'ReYogaSMC/WMI/IdeaWMI.cpp').read_text(encoding='utf-8')
        wmi_hdr = (ROOT / 'ReYogaSMC/WMI/IdeaWMI.hpp').read_text(encoding='utf-8')
        cache_struct = (
            function(wmi_hdr, 'struct LenovoCapData01')
            + ';\n'
            + function(wmi_hdr, 'struct LenovoFanRange')
            + ';\n'
            + function(wmi_hdr, 'struct LenovoOtherModePowerCache')
            + ';\n'
            + function(wmi_hdr, 'struct LenovoOtherModeCache')
        )
        constants = wmi_src.split('namespace {', 1)[1].split('inline UInt32 readLE32(', 1)[0]
        le_read_fn = function(wmi_src, 'inline UInt32 readLE32(')
        le_write_fn = function(wmi_src, 'inline void writeLE32(')
        make_attr_fn = function(wmi_src, 'inline UInt32 makeOtherModeAttrId(')
        cap_sup_fn = function(wmi_src, 'bool capData00GetAttrSupport(')
        cap_fn = function(wmi_src, 'bool capData00HasReadableAttr(')
        decode_fn = function(wmi_src, 'bool decodeWMIUInt32(')
        eval_fn = function(wmi_src, 'bool evaluateOtherModeAttr(')
        set_attr_fn = function(wmi_src, 'bool setOtherModeAttr(')
        hk_ver_fn = function(wmi_src, 'bool querySuperHotkeyVersion(')
        cap01_fn = function(wmi_src, 'bool queryLenovoCapData01(')
        fantest_fn = function(wmi_src, 'bool queryLenovoFanTestData(')
        rpm_fn = function(wmi_src, 'bool queryLenovoOtherModeFanRPM(')
        fanrange_fn = function(wmi_src, 'bool queryLenovoOtherModeFanRange(')
        temp_fn = function(wmi_src, 'bool queryLenovoOtherModeTemperature(')
        fs_sup_fn = function(wmi_src, 'bool supportsLenovoOtherModeFanFullSpeed(')
        fs_get_fn = function(wmi_src, 'bool getLenovoOtherModeFanFullSpeed(')
        fs_set_fn = function(wmi_src, 'bool setLenovoOtherModeFanFullSpeed(')
        ft_sup_fn = function(wmi_src, 'bool supportsLenovoOtherModeFanTarget(')
        ft_set_fn = function(wmi_src, 'bool setLenovoOtherModeFanTarget(')
        pwr_get_fn = function(wmi_src, 'bool queryLenovoOtherModePowerLimit(')
        pwr_set_fn = function(wmi_src, 'bool setLenovoOtherModePowerLimit(')
        hk_reg = function(wmi_src, 'const char *IdeaWMIHotkey::registerEvent(')
        hk_ev = function(wmi_src, 'void IdeaWMIHotkey::ACPIEvent(')
        hk_consume = function(wmi_src, 'bool IdeaWMIHotkey::consumeThermalRefresh(')
        hk_proc = function(wmi_src, 'void IdeaWMIHotkey::processWMI(')
        hk_mute = function(wmi_src, 'bool IdeaWMIHotkey::setMuteLED(')
        hk_mic = function(wmi_src, 'bool IdeaWMIHotkey::setMicMuteLED(')

        gz_src = (ROOT / 'ReYogaSMC/WMI/IdeaWMIGameZone.cpp').read_text(encoding='utf-8')
        cpu_limit_fns = '\n'.join(
            function(gz_src, signature)
            for signature in (
                'bool IdeaWMIGameZone::setCPUMethodData(',
                'LegionCustomLimits::ReadStatus IdeaWMIGameZone::readCPUMethodLimit(',
                'LegionCustomLimits::ReadStatus IdeaWMIGameZone::readOtherModeLimit(',
                'bool IdeaWMIGameZone::getCPULimit(',
                'bool IdeaWMIGameZone::setCPULimit(',
                'bool IdeaWMIGameZone::cpuLimitUsesOtherMode(',
                'const char *IdeaWMIGameZone::cpuLimitBackend(',
            )
        )

        harness = f'''
#include "ReYogaSMC/Platform/LegionCustomLimits.hpp"
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <vector>

using UInt8 = uint8_t;
using UInt32 = uint32_t;
using UInt64 = uint64_t;
using IOReturn = int;
constexpr IOReturn kIOReturnSuccess = 0;
constexpr IOReturn kIOReturnError = -1;
#define LENOVO_OTHER_MODE_METHOD "dc2a8805-3a8c-41ba-a6f7-092e0089cd3b"
#define LENOVO_CPU_METHOD "14afd777-106f-4c9b-b334-d388dc7809be"
#define LENOVO_CAPDATA00_DATA "362a3afe-3d96-4665-8530-96dad5bb300e"
#define LENOVO_CAPDATA01_DATA "7a8f5407-cb67-4d6e-b547-39b3be018154"
#define LENOVO_FAN_TEST_DATA "b642801b-3d21-45de-90ae-6e86f164fb21"
#define LENOVO_SUPER_HOTKEY_METHOD "ce6c0974-0407-4f50-88ba-4fc3b6559ad8"
#define LENOVO_FN_KEYS_WMI_EVENT "8fc0de0c-b4e4-43fd-b0f3-8871711c1294"
namespace ReYogaControl {{ constexpr unsigned kMaxValidFanRPM = 20000; }}
#define DebugLog(...) ((void)0)
#define OSSafeReleaseNULL(x) do {{ if (x) {{ (x)->release(); (x) = nullptr; }} }} while (0)

struct OSObject {{
    virtual ~OSObject() = default;
    void release() {{ delete this; }}
}};
struct OSString : OSObject {{
    std::string s;
    explicit OSString(const char *str) : s(str) {{}}
    bool isEqualTo(const char *other) const {{ return s == other; }}
}};
struct OSNumber : OSObject {{
    UInt32 v{{0}};
    OSNumber(uint64_t val, unsigned) : v(static_cast<UInt32>(val)) {{}}
    static OSNumber *withNumber(uint64_t val, unsigned bits) {{ return new OSNumber(val, bits); }}
    UInt32 unsigned32BitValue() const {{ return v; }}
}};
struct OSData : OSObject {{
    std::vector<UInt8> buf;
    OSData(const void *p, unsigned len) {{
        const auto *b = static_cast<const UInt8 *>(p);
        buf.assign(b, b + len);
    }}
    static OSData *withBytes(const void *p, unsigned len) {{ return new OSData(p, len); }}
    unsigned getLength() const {{ return static_cast<unsigned>(buf.size()); }}
    const void *getBytesNoCopy() const {{ return buf.data(); }}
}};
struct OSArray : OSObject {{
    std::vector<OSObject *> items;
    ~OSArray() override {{ for (auto *i : items) delete i; }}
    OSObject *getObject(unsigned idx) const {{ return idx < items.size() ? items[idx] : nullptr; }}
}};

template <typename T> T *OSDynamicCastImpl(OSObject *obj);
template <> OSNumber *OSDynamicCastImpl<OSNumber>(OSObject *obj) {{ return dynamic_cast<OSNumber *>(obj); }}
template <> OSData *OSDynamicCastImpl<OSData>(OSObject *obj) {{ return dynamic_cast<OSData *>(obj); }}
template <> OSArray *OSDynamicCastImpl<OSArray>(OSObject *obj) {{ return dynamic_cast<OSArray *>(obj); }}
#define OSDynamicCast(Type, obj) OSDynamicCastImpl<Type>(static_cast<OSObject *>(obj))

{game_zone_constants()}
{cache_struct};

struct WMI {{
    struct CapRec {{ UInt32 id; UInt32 sup; }};
    struct Cap01Rec {{ UInt32 id; UInt32 sup; UInt32 def; UInt32 step; UInt32 minVal; UInt32 maxVal; }};
    bool hasOther{{true}};
    std::vector<CapRec> caps;
    std::vector<Cap01Rec> caps01;
    std::vector<UInt8> fanTestBlob;
    std::map<UInt32, UInt32> attrValues;
    bool useDataBlob{{false}};
    bool useCap01Blob{{false}};
    unsigned cap01FailuresLeft{{0}};
    unsigned cap01BadInstance{{~0U}};
    UInt32 setReturnValue{{0}};
    UInt32 micVer{{25}}, audioVer{{27}};
    UInt32 nextEventCode{{0x3d}};
    bool useDataReturn{{false}};
    bool useVoidSetReturn{{false}};
    bool superHotkeyRejectDataInput{{false}};
    bool superHotkeyDataReturn{{false}};
    UInt32 superHotkeyDataCalls{{0}};
    UInt32 superHotkeyNumberCalls{{0}};
    UInt32 returnDataLength{{4}};
    std::vector<std::vector<UInt8>> hotkeyPayloads;
    // CPU method (WMB3) records by getter ID, {{current, default, step, min, max}}; empty when not implemented.
    std::map<UInt32, std::vector<UInt32>> cpuMethod;
    bool cpuMethodFails{{false}};
    bool cpuMethodIgnoresWrites{{false}};
    bool hasMethod(const char *guid) const {{
        return !strcmp(guid, LENOVO_CPU_METHOD) ? !cpuMethod.empty() || cpuMethodFails
                                                : hasOther && !strcmp(guid, LENOVO_OTHER_MODE_METHOD);
    }}
    UInt8 getInstanceCount(const char *guid) const {{
        if (!strcmp(guid, LENOVO_CAPDATA00_DATA)) return static_cast<UInt8>(caps.size());
        if (!strcmp(guid, LENOVO_CAPDATA01_DATA)) return static_cast<UInt8>(caps01.size());
        if (!strcmp(guid, LENOVO_FAN_TEST_DATA)) return fanTestBlob.empty() ? 0 : 1;
        return 0;
    }}
    IOReturn queryBlock(const char *guid, UInt32 instance, OSObject **out, bool) {{
        if (!strcmp(guid, LENOVO_FAN_TEST_DATA)) {{
            if (instance != 0 || fanTestBlob.empty()) return kIOReturnError;
            *out = OSData::withBytes(fanTestBlob.data(), static_cast<unsigned>(fanTestBlob.size()));
            return kIOReturnSuccess;
        }}
        if (!strcmp(guid, LENOVO_CAPDATA01_DATA)) {{
            if (instance >= caps01.size()) return kIOReturnError;
            if (instance == cap01BadInstance) return kIOReturnError;
            if (cap01FailuresLeft) {{ --cap01FailuresLeft; return kIOReturnError; }}
            const auto &r = caps01[instance];
            if (useCap01Blob) {{
                UInt32 recs[6] = {{r.id, r.sup, r.def, r.step, r.minVal, r.maxVal}};
                *out = OSData::withBytes(recs, sizeof(recs));
                return kIOReturnSuccess;
            }}
            auto *arr = new OSArray;
            arr->items.push_back(OSNumber::withNumber(r.id, 32));
            arr->items.push_back(OSNumber::withNumber(r.sup, 32));
            arr->items.push_back(OSNumber::withNumber(r.def, 32));
            arr->items.push_back(OSNumber::withNumber(r.step, 32));
            arr->items.push_back(OSNumber::withNumber(r.minVal, 32));
            arr->items.push_back(OSNumber::withNumber(r.maxVal, 32));
            *out = arr;
            return kIOReturnSuccess;
        }}
        if (instance >= caps.size()) return kIOReturnError;
        if (useDataBlob) {{
            UInt32 recs[3] = {{caps[instance].id, caps[instance].sup, 1U}};
            *out = OSData::withBytes(recs, sizeof(recs));
            return kIOReturnSuccess;
        }}
        auto *arr = new OSArray;
        arr->items.push_back(OSNumber::withNumber(caps[instance].id, 32));
        arr->items.push_back(OSNumber::withNumber(caps[instance].sup, 32));
        arr->items.push_back(OSNumber::withNumber(1, 32));
        *out = arr;
        return kIOReturnSuccess;
    }}
    bool getEventData(UInt32, OSObject **out) {{
        *out = OSNumber::withNumber(nextEventCode, 32);
        return true;
    }}
    IOReturn evaluateInteger(const char *guid, UInt8, UInt32 methodId, UInt32 *result, OSObject *input, bool) {{
        auto *num = OSDynamicCast(OSNumber, input);
        if (!strcmp(guid, LENOVO_SUPER_HOTKEY_METHOD) && methodId == 1 && num) {{
            if (num->unsigned32BitValue() == 20) {{ *result = micVer; return kIOReturnSuccess; }}
            if (num->unsigned32BitValue() == 26) {{ *result = audioVer; return kIOReturnSuccess; }}
        }}
        return kIOReturnError;
    }}
    IOReturn evaluateMethod(const char *guid, UInt8, UInt32 methodId, OSObject **out, OSObject *input, bool) {{
        if (!strcmp(guid, LENOVO_CPU_METHOD)) {{
            if (cpuMethodFails) return kIOReturnError;
            auto getter = cpuMethod.find(methodId);
            if (getter != cpuMethod.end()) {{
                *out = OSData::withBytes(getter->second.data(), 20);
            }} else if (cpuMethod.count(methodId - 1)) {{
                if (!cpuMethodIgnoresWrites)
                    cpuMethod[methodId - 1][0] = OSDynamicCast(OSNumber, input)->unsigned32BitValue();
            }}
            return kIOReturnSuccess;
        }}
        if (!strcmp(guid, LENOVO_OTHER_MODE_METHOD) && methodId == 17) {{
            auto *d = OSDynamicCast(OSData, input);
            assert(d && d->getLength() == 8);
            const auto *b = static_cast<const UInt8 *>(d->getBytesNoCopy());
            const UInt32 attrId = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24);
            const UInt32 pad = UInt32(b[4]) | (UInt32(b[5]) << 8) | (UInt32(b[6]) << 16) | (UInt32(b[7]) << 24);
            assert(pad == 0);
            auto it = attrValues.find(attrId);
            if (it == attrValues.end()) return kIOReturnError;
            if (useDataReturn) {{
                const UInt32 v = it->second;
                UInt8 raw[4] = {{static_cast<UInt8>(v & 0xFFU), static_cast<UInt8>((v >> 8) & 0xFFU),
                                 static_cast<UInt8>((v >> 16) & 0xFFU), static_cast<UInt8>((v >> 24) & 0xFFU)}};
                *out = OSData::withBytes(raw, returnDataLength < 4 ? returnDataLength : 4);
            }} else {{
                *out = OSNumber::withNumber(it->second, 32);
            }}
            return kIOReturnSuccess;
        }}
        if (!strcmp(guid, LENOVO_OTHER_MODE_METHOD) && methodId == 18) {{
            auto *d = OSDynamicCast(OSData, input);
            assert(d && d->getLength() == 8);
            const auto *b = static_cast<const UInt8 *>(d->getBytesNoCopy());
            const UInt32 attrId = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24);
            const UInt32 value = UInt32(b[4]) | (UInt32(b[5]) << 8) | (UInt32(b[6]) << 16) | (UInt32(b[7]) << 24);
            attrValues[attrId] = value;
            if (useVoidSetReturn) {{
                *out = nullptr;
            }} else if (useDataReturn) {{
                const UInt32 v = setReturnValue;
                UInt8 raw[4] = {{static_cast<UInt8>(v & 0xFFU), static_cast<UInt8>((v >> 8) & 0xFFU),
                                 static_cast<UInt8>((v >> 16) & 0xFFU), static_cast<UInt8>((v >> 24) & 0xFFU)}};
                *out = OSData::withBytes(raw, returnDataLength < 4 ? returnDataLength : 4);
            }} else {{
                *out = OSNumber::withNumber(setReturnValue, 32);
            }}
            return kIOReturnSuccess;
        }}
        if (!strcmp(guid, LENOVO_SUPER_HOTKEY_METHOD) && methodId == 1) {{
            UInt32 queryId = 0;
            if (auto *d = OSDynamicCast(OSData, input)) {{
                assert(d->getLength() == 4);
                ++superHotkeyDataCalls;
                if (superHotkeyRejectDataInput) return kIOReturnError;
                const auto *b = static_cast<const UInt8 *>(d->getBytesNoCopy());
                queryId = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24);
            }} else if (auto *n = OSDynamicCast(OSNumber, input)) {{
                ++superHotkeyNumberCalls;
                queryId = n->unsigned32BitValue();
            }} else {{
                return kIOReturnError;
            }}
            UInt32 ver = 0;
            if (queryId == 20) ver = micVer;
            else if (queryId == 26) ver = audioVer;
            else return kIOReturnError;
            if (superHotkeyDataReturn) {{
                UInt8 raw[4] = {{static_cast<UInt8>(ver & 0xFFU), static_cast<UInt8>((ver >> 8) & 0xFFU),
                                 static_cast<UInt8>((ver >> 16) & 0xFFU), static_cast<UInt8>((ver >> 24) & 0xFFU)}};
                *out = OSData::withBytes(raw, 4);
            }} else {{
                *out = OSNumber::withNumber(ver, 32);
            }}
            return kIOReturnSuccess;
        }}
        if (!strcmp(guid, LENOVO_SUPER_HOTKEY_METHOD) && methodId == 2) {{
            auto *d = OSDynamicCast(OSData, input);
            assert(d && d->getLength() == 4);
            const auto *b = static_cast<const UInt8 *>(d->getBytesNoCopy());
            hotkeyPayloads.emplace_back(b, b + 4);
            return kIOReturnSuccess;
        }}
        return kIOReturnError;
    }}
}};

namespace {{
{constants}
{le_read_fn}
{le_write_fn}
{make_attr_fn}
{cap_sup_fn}
{cap_fn}
{decode_fn}
{eval_fn}
{set_attr_fn}
{hk_ver_fn}
}}
{cap01_fn}
{fantest_fn}
{rpm_fn}
{fanrange_fn}
{temp_fn}
{fs_sup_fn}
{fs_get_fn}
{fs_set_fn}
{ft_sup_fn}
{ft_set_fn}
{pwr_get_fn}
{pwr_set_fn}

struct ReYogaWMI {{
    UInt32 superEventCount{{0}};
    virtual void ACPIEvent(UInt32) {{ ++superEventCount; }}
}};

bool amdProcessor = true;
bool isAMDProcessor() {{
    return amdProcessor;
}}

struct IdeaWMIGameZone {{
    WMI *YWMI{{nullptr}};
    LenovoOtherModeCache otherModeCache;
    LegionCustomLimits::Interface cpuLimitInterface[LegionCustomLimits::kCount]{{}};
    bool setCPUMethodData(UInt32 methodId, UInt32 value);
    LegionCustomLimits::ReadStatus readCPUMethodLimit(const LegionCustomLimits::Descriptor &desc, UInt32 out[5],
                                                      bool *hasDefault, OSData **rawOut);
    LegionCustomLimits::ReadStatus readOtherModeLimit(const LegionCustomLimits::Descriptor &desc,
                                                      UInt32 activeThermalMode, UInt32 out[5], bool *hasDefault);
    bool getCPULimit(unsigned index, UInt32 activeThermalMode, UInt32 out[5], bool *hasDefault = nullptr,
                     OSData **rawOut = nullptr, LegionCustomLimits::ReadStatus *status = nullptr);
    bool setCPULimit(unsigned index, UInt32 value);
    const char *cpuLimitBackend(unsigned index) const;
    bool cpuLimitUsesOtherMode(unsigned index) const;
}};
{cpu_limit_fns}

struct IdeaWMIHotkey : ReYogaWMI {{
    using super = ReYogaWMI;
    static constexpr const char *feature = "Super Hotkey";
    WMI *YWMI{{nullptr}};
    UInt32 fnKeyEvent{{0xd0}};
    std::atomic<bool> thermalRefreshPending{{false}};
    bool muteLEDSupport{{false}}, micMuteLEDSupport{{false}};
    std::map<std::string, UInt32> props;
    void setProperty(const char *, const char *) {{}}
    void setProperty(const char *k, bool v) {{ props[k] = v ? 1U : 0U; }}
    void setProperty(const char *k, UInt32 v, unsigned) {{ props[k] = v; }}
    const char *registerEvent(OSString *guid, UInt32 id);
    void ACPIEvent(UInt32 argument) override;
    bool consumeThermalRefresh();
    void processWMI();
    bool setMuteLED(bool muted);
    bool setMicMuteLED(bool muted);
}};

using std::atomic_exchange_explicit;
using std::atomic_init;
using std::atomic_store_explicit;
using std::memory_order_acq_rel;
using std::memory_order_release;

{hk_reg}
{hk_ev}
{hk_consume}
{hk_proc}
{hk_mute}
{hk_mic}

int main() {{
    // 1. Yoga Pro 7 14IAH10 layout: 0x04030001 sup=7, 0x04030002 sup=0, 0x04030004 sup=7 -> Fan2 maps to 0x04030004
    WMI yoga;
    yoga.caps = {{{{0x04030001U, 7}}, {{0x04030002U, 0}}, {{0x04030004U, 7}}, {{0x05040000U, 3}}, {{0x05050000U, 3}}}};
    yoga.attrValues[0x04030001U] = 2400;
    yoga.attrValues[0x04030004U] = 2900;
    yoga.attrValues[0x05040000U] = 62;
    yoga.attrValues[0x05050000U] = 55;
    LenovoOtherModeCache cache;
    UInt32 val = 0;
    assert(queryLenovoOtherModeFanRPM(&yoga, 0, &val, cache) && val == 2400);
    assert(queryLenovoOtherModeFanRPM(&yoga, 1, &val, cache) && val == 2900);
    assert(queryLenovoOtherModeTemperature(&yoga, kOtherModeCPUTempAttr, &val, cache.cpuTempState) && val == 62);
    assert(queryLenovoOtherModeTemperature(&yoga, kOtherModeGPUTempAttr, &val, cache.gpuTempState) && val == 55);
    // Out-of-range temperature >= 125 must fail
    yoga.attrValues[kOtherModeCPUTempAttr] = 125;
    assert(!queryLenovoOtherModeTemperature(&yoga, kOtherModeCPUTempAttr, &val, cache.cpuTempState));

    // 2. OtherMode + CapData00 (OSData 12-byte record layout), single fan
    WMI blob;
    blob.useDataBlob = true;
    blob.caps = {{{{0x04030001U, 7}}, {{0x04030002U, 0}}}};
    blob.attrValues[0x04030001U] = 2100;
    LenovoOtherModeCache bcache;
    assert(queryLenovoOtherModeFanRPM(&blob, 0, &val, bcache) && val == 2100);
    assert(!queryLenovoOtherModeFanRPM(&blob, 1, &val, bcache));

    // 3. Fail closed when CapData00 missing
    WMI noCap;
    LenovoOtherModeCache ncache;
    assert(!queryLenovoOtherModeFanRPM(&noCap, 0, &val, ncache));
    assert(!queryLenovoOtherModeTemperature(&noCap, 0x05040000U, &val, ncache.cpuTempState));

    // 4. Super Hotkey version probe (20->25, 26->27), LED payloads (4/5, 1/2), and 8fc0de0c events
    IdeaWMIHotkey hk;
    hk.YWMI = &yoga;
    hk.processWMI();
    assert(hk.micMuteLEDSupport && hk.muteLEDSupport);
    assert(hk.setMuteLED(true) && yoga.hotkeyPayloads.back()[0] == 4);
    assert(hk.setMuteLED(false) && yoga.hotkeyPayloads.back()[0] == 5);
    assert(hk.setMicMuteLED(true) && yoga.hotkeyPayloads.back()[0] == 1);
    assert(hk.setMicMuteLED(false) && yoga.hotkeyPayloads.back()[0] == 2);
    OSString fnGuid(LENOVO_FN_KEYS_WMI_EVENT), otherGuid("00000000-0000-0000-0000-000000000000");
    assert(!hk.registerEvent(&otherGuid, 0xD1));
    assert(hk.registerEvent(&fnGuid, 0xD0) != nullptr);
    hk.ACPIEvent(0xD0);
    assert(hk.props["LastFnKeyEvent"] == 0x3d && hk.consumeThermalRefresh() && !hk.consumeThermalRefresh());
    yoga.nextEventCode = 0x0d;
    hk.ACPIEvent(0xD0);
    assert(hk.props["CameraShutterActive"] == 1);
    yoga.nextEventCode = 0x0c;
    hk.ACPIEvent(0xD0);
    assert(hk.props["CameraShutterActive"] == 0);
    hk.ACPIEvent(0xD9);
    assert(hk.superEventCount == 1);

    // 5. FanTestData (b642801b) for 3-fan Legion Pro 7 layout [1,2,4] matching fanAttrs [0x04030001, 0x04030002]
    WMI legion;
    legion.useCap01Blob = true;
    legion.caps = {{{{0x04030001U, 7}}, {{0x04030002U, 7}}, {{0x04020000U, 7}}}};
    const UInt32 ft3[10] = {{3, 1, 2, 4, 5200, 5400, 6500, 1600, 1700, 2300}};
    const auto *ftBytes = reinterpret_cast<const UInt8 *>(ft3);
    legion.fanTestBlob.assign(ftBytes, ftBytes + sizeof(ft3));
    LenovoOtherModeCache lcache;
    LenovoFanRange fr{{}};
    assert(queryLenovoOtherModeFanRange(&legion, 0, &fr, lcache) && fr.minRPM == 1600 && fr.maxRPM == 5200);
    assert(queryLenovoOtherModeFanRange(&legion, 1, &fr, lcache) && fr.minRPM == 1700 && fr.maxRPM == 5400);
    // Reject truncated FanTestData blob
    WMI badFt;
    badFt.fanTestBlob = {{3, 0, 0, 0, 1, 0, 0, 0}};
    const UInt32 twoIds[2] = {{0x04030001U, 0x04030002U}};
    LenovoFanRange outFr[2];
    assert(!queryLenovoFanTestData(&badFt, twoIds, outFr));

    // 6. OtherMode FanFullSpeed (0x04020000) & FanTargetRPM (0x04030001) via CapData00 + FanTestData
    legion.attrValues[0x04020000U] = 0;
    legion.setReturnValue = 1;
    bool fsEnabled = false;
    assert(supportsLenovoOtherModeFanFullSpeed(&legion, lcache));
    assert(setLenovoOtherModeFanFullSpeed(&legion, true, lcache));
    assert(getLenovoOtherModeFanFullSpeed(&legion, &fsEnabled, lcache) && fsEnabled);
    assert(supportsLenovoOtherModeFanTarget(&legion, 0, lcache));
    assert(!setLenovoOtherModeFanTarget(&legion, 0, 1200, lcache)); // below min 1600
    assert(!setLenovoOtherModeFanTarget(&legion, 0, 5500, lcache)); // above max 5200
    assert(!setLenovoOtherModeFanTarget(&legion, 0, 2050, lcache)); // not multiple of 100
    assert(setLenovoOtherModeFanTarget(&legion, 0, 2400, lcache) && lcache.fanTargetRPM[0] == 2400);
    assert(legion.attrValues[0x04030001U] == 2400);
    assert(setLenovoOtherModeFanTarget(&legion, 0, 0, lcache) && lcache.fanTargetRPM[0] == 0);
    // A write can reach firmware before an invalid response reports failure.
    // Keep the confirmed command cache unchanged; the VPC tracks recovery separately.
    legion.setReturnValue = 9;
    assert(!setLenovoOtherModeFanTarget(&legion, 0, 2400, lcache));
    assert(legion.attrValues[0x04030001U] == 2400 && lcache.fanTargetRPM[0] == 0);
    legion.setReturnValue = 1;
    assert(setLenovoOtherModeFanTarget(&legion, 0, 0, lcache));
    assert(legion.attrValues[0x04030001U] == 0 && lcache.fanTargetRPM[0] == 0);

    // 7. Native CapData01 + OtherMode CPU power limit (SPPT 0x0101FF00 sup=7)
    // Verify 4-byte LE OSData responses, void SET return, and activeThermalMode gating.
    legion.useDataReturn = true;
    legion.caps01 = {{{{0x01010100U, 1, 55, 1, 45, 95}}, {{0x0101FF00U, 7, 75, 1, 45, 140}}}};
    legion.attrValues[0x01010000U] = 80;
    legion.attrValues[0x0101FF00U] = 80;
    UInt32 pwrRange[4]{{}};
    bool writable = false, customOnly = false;
    assert(queryLenovoOtherModePowerLimit(&legion, 0x01U, 2, pwrRange, &writable, &customOnly, lcache.powerCache[0]));
    assert(!writable && customOnly && pwrRange[0] == 80 && pwrRange[2] == 45 && pwrRange[3] == 140);
    assert(!setLenovoOtherModePowerLimit(&legion, 0x01U, 90, 2, lcache.powerCache[0]));
    assert(queryLenovoOtherModePowerLimit(&legion, 0x01U, 0xFFU, pwrRange, &writable, &customOnly, lcache.powerCache[0]));
    assert(writable && !customOnly);
    legion.useVoidSetReturn = true;
    assert(setLenovoOtherModePowerLimit(&legion, 0x01U, 90, 0xFFU, lcache.powerCache[0]));
    assert(legion.attrValues[0x0101FF00U] == 90 && legion.attrValues[0x01010000U] == 80);
    // Short (<4 byte) OSData response must fail closed.
    legion.useVoidSetReturn = false;
    legion.returnDataLength = 2;
    assert(!queryLenovoOtherModePowerLimit(&legion, 0x01U, 0xFFU, pwrRange, &writable, &customOnly, lcache.powerCache[0]));
    legion.returnDataLength = 4;
    legion.useDataReturn = false;
    // Fan ID 3 (0x04030003) discovery must work.
    WMI fan3;
    fan3.caps = {{{{0x04030003U, 7}}}};
    fan3.attrValues[0x04030003U] = 3100;
    LenovoOtherModeCache f3cache;
    assert(queryLenovoOtherModeFanRPM(&fan3, 0, &val, f3cache) && val == 3100);
    // cdModeId == 0x00 must still reject writes in non-Custom thermal mode, and retry cvModeFound when initially unready.
    WMI delayPwr;
    delayPwr.caps01 = {{{{0x01020000U, 7, 60, 1, 30, 80}}}};
    LenovoOtherModePowerCache dCache;
    assert(!queryLenovoOtherModePowerLimit(&delayPwr, 0x02U, 2, pwrRange, &writable, &customOnly, dCache));
    assert(!dCache.cvModeFound);
    delayPwr.attrValues[0x01020000U] = 60;
    assert(queryLenovoOtherModePowerLimit(&delayPwr, 0x02U, 2, pwrRange, &writable, &customOnly, dCache));
    assert(dCache.cvModeFound && dCache.cvModeId == 0x00U && !writable && customOnly);
    assert(queryLenovoOtherModePowerLimit(&delayPwr, 0x02U, 0xFFU, pwrRange, &writable, &customOnly, dCache));
    assert(writable && !customOnly);
    // Read-only CapData01 (sup=3, missing SET bit 4) never allows writes
    WMI roPwr;
    roPwr.caps01 = {{{{0x01020000U, 3, 60, 1, 30, 80}}}};
    roPwr.attrValues[0x01020000U] = 60;
    LenovoOtherModePowerCache roCache;
    assert(queryLenovoOtherModePowerLimit(&roPwr, 0x02U, 0xFFU, pwrRange, &writable, &customOnly, roCache));
    assert(!writable && !customOnly);
    assert(!setLenovoOtherModePowerLimit(&roPwr, 0x02U, 65, 0xFFU, roCache));
    // Custom-only (cdModeId == 0xFF) booting outside Custom where 0xFF returns 0 must still write 0xFF later.
    WMI customBoot;
    customBoot.caps01 = {{{{0x0101FF00U, 7, 75, 1, 45, 140}}}};
    customBoot.attrValues[0x0101FF00U] = 0;
    customBoot.attrValues[0x01010000U] = 70;
    LenovoOtherModePowerCache cCache;
    assert(queryLenovoOtherModePowerLimit(&customBoot, 0x01U, 2, pwrRange, &writable, &customOnly, cCache));
    assert(cCache.cdModeId == 0xFFU && cCache.cvModeId == 0x00U && !writable && customOnly);
    customBoot.attrValues[0x0101FF00U] = 75;
    assert(queryLenovoOtherModePowerLimit(&customBoot, 0x01U, 0xFFU, pwrRange, &writable, &customOnly, cCache));
    assert(cCache.cvModeId == 0xFFU && writable && !customOnly && pwrRange[0] == 75);
    assert(setLenovoOtherModePowerLimit(&customBoot, 0x01U, 95, 0xFFU, cCache));
    assert(customBoot.attrValues[0x0101FF00U] == 95 && customBoot.attrValues[0x01010000U] == 70);
    // Until Custom reports a value, edits use the mode-independent attribute. Reset returns that one,
    // also when Custom starts to answer in between.
    WMI lateCustom;
    lateCustom.setReturnValue = 1;
    lateCustom.caps01 = {{{{0x0101FF00U, 7, 75, 1, 45, 140}}}};
    lateCustom.attrValues[0x0101FF00U] = 0;
    lateCustom.attrValues[0x01010000U] = 70;
    LenovoOtherModePowerCache lateCache;
    assert(setLenovoOtherModePowerLimit(&lateCustom, 0x01U, 95, 0xFFU, lateCache));
    assert(lateCustom.attrValues[0x01010000U] == 95);
    lateCustom.attrValues[0x0101FF00U] = 75;
    assert(setLenovoOtherModePowerLimit(&lateCustom, 0x01U, 70, 0xFFU, lateCache));
    assert(lateCustom.attrValues[0x01010000U] == 70 && lateCustom.attrValues[0x0101FF00U] == 75);
    // An unreadable capability record is tried again, a bounded number of times; a missing one is not.
    WMI flaky;
    flaky.caps01 = {{{{0x0101FF00U, 7, 75, 1, 45, 140}}}};
    flaky.attrValues[0x0101FF00U] = 80;
    flaky.cap01FailuresLeft = 1;
    LenovoOtherModePowerCache flakyCache;
    assert(!queryLenovoOtherModePowerLimit(&flaky, 0x01U, 0xFFU, pwrRange, &writable, &customOnly, flakyCache));
    assert(!flakyCache.probed);
    assert(queryLenovoOtherModePowerLimit(&flaky, 0x01U, 0xFFU, pwrRange, &writable, &customOnly, flakyCache));
    assert(writable && pwrRange[0] == 80);
    LenovoOtherModePowerCache deadCache;
    flaky.cap01FailuresLeft = 1000;
    for (unsigned i = 0; i < 20; ++i)
        assert(!queryLenovoOtherModePowerLimit(&flaky, 0x01U, 0xFFU, pwrRange, &writable, &customOnly, deadCache));
    // The last scan goes through both modes, so it takes one read more.
    assert(deadCache.probed && flaky.cap01FailuresLeft == 1000 - kCapData01ProbeAttempts - 1);
    // One record that never reads does not hide a mode-independent attribute.
    WMI holed;
    holed.caps01 = {{{{0U, 0, 0, 0, 0, 0}}, {{0x01010000U, 7, 75, 1, 45, 140}}}};
    holed.cap01BadInstance = 0;
    holed.attrValues[0x01010000U] = 80;
    LenovoOtherModePowerCache holedCache;
    bool holedFound = false;
    for (unsigned i = 0; i < kCapData01ProbeAttempts; ++i)
        holedFound = queryLenovoOtherModePowerLimit(&holed, 0x01U, 0xFFU, pwrRange, &writable, &customOnly, holedCache);
    assert(holedFound && writable && pwrRange[0] == 80);
    LenovoOtherModePowerCache absentCache;
    flaky.cap01FailuresLeft = 0;
    assert(!queryLenovoOtherModePowerLimit(&flaky, 0x02U, 0xFFU, pwrRange, &writable, &customOnly, absentCache));
    assert(absentCache.probed && !absentCache.failedProbes);
    // Set status == 2 must fail.
    legion.setReturnValue = 2;
    assert(!setOtherModeAttr(&legion, 0x0101FF00U, 95));
    legion.setReturnValue = 1;

    // Extended CPU limits. Newer firmware describes them in CapData01 (peak 3, temperature 4, APU 5, cross-load 6).
    using LegionCustomLimits::ReadStatus;
    const unsigned peak = 0, temperature = 1, apu = 2, crossLoad = 3;
    UInt32 limit[5]{{}};
    bool hasDefault = false;
    ReadStatus limitStatus = ReadStatus::ok;
    WMI gen8;
    gen8.setReturnValue = 1;
    gen8.caps01 = {{{{0x0103FF00U, 7, 100, 1, 45, 160}}, {{0x0104FF00U, 7, 0, 1, 85, 100}}, {{0x0106FF00U, 3, 45, 1, 15, 55}}}};
    gen8.attrValues[0x0103FF00U] = 120;
    gen8.attrValues[0x01030200U] = 70;
    gen8.attrValues[0x0104FF00U] = 95;
    gen8.attrValues[0x0106FF00U] = 45;
    IdeaWMIGameZone zone;
    zone.YWMI = &gen8;
    assert(zone.getCPULimit(peak, 0xFFU, limit, &hasDefault, nullptr, &limitStatus) && limitStatus == ReadStatus::ok);
    assert(limit[0] == 120 && limit[1] == 1 && limit[2] == 45 && limit[3] == 160 && limit[4] == 100 && hasDefault);
    assert(!strcmp(zone.cpuLimitBackend(peak), "WMI CapData01"));
    // Another thermal mode reports its own value and stays readable for the locked row.
    assert(zone.getCPULimit(peak, 2, limit) && limit[0] == 70);
    // A default outside the range is dropped, not the limit.
    assert(zone.getCPULimit(temperature, 0xFFU, limit, &hasDefault) && limit[0] == 95 && !hasDefault);
    // A capability without SET and one that is not described are not offered.
    assert(!zone.getCPULimit(crossLoad, 0xFFU, limit, nullptr, nullptr, &limitStatus));
    assert(limitStatus == ReadStatus::unsupported);
    assert(!zone.getCPULimit(apu, 0xFFU, limit, nullptr, nullptr, &limitStatus) &&
           limitStatus == ReadStatus::unsupported);
    assert(zone.setCPULimit(peak, 130) && gen8.attrValues[0x0103FF00U] == 130 && gen8.attrValues[0x01030200U] == 70);
    assert(!zone.setCPULimit(peak, 161) && gen8.attrValues[0x0103FF00U] == 130);

    // The CPU method that hardware results cover stays first when firmware offers both.
    WMI both = gen8;
    both.cpuMethod = {{{{8, {{90, 65, 1, 35, 95}}}}}};
    IdeaWMIGameZone gen7;
    gen7.YWMI = &both;
    assert(gen7.getCPULimit(peak, 0xFFU, limit) && limit[0] == 90 && limit[3] == 95);
    assert(!strcmp(gen7.cpuLimitBackend(peak), "WMI CPU"));
    assert(gen7.setCPULimit(peak, 80) && both.cpuMethod[8][0] == 80 && both.attrValues[0x0103FF00U] == 130);
    // Firmware that accepts a write without applying it is a failure.
    both.cpuMethodIgnoresWrites = true;
    assert(!gen7.setCPULimit(peak, 75) && both.cpuMethod[8][0] == 80);
    // Once bound, a failing interface never hands a saved limit to the other one.
    both.cpuMethodFails = true;
    assert(!gen7.getCPULimit(peak, 0xFFU, limit, nullptr, nullptr, &limitStatus));
    assert(limitStatus == ReadStatus::transientError);
    assert(!gen7.setCPULimit(peak, 90) && both.attrValues[0x0103FF00U] == 130);

    // A CPU method that answers with a current value of 0 gives way to a usable CapData01 limit, and its
    // reply is not exported as that limit's.
    WMI zero = gen8;
    zero.cpuMethod = {{{{8, {{0, 65, 1, 35, 95}}}}, {{16, {{0, 45, 1, 15, 55}}}}}};
    IdeaWMIGameZone zeroZone;
    zeroZone.YWMI = &zero;
    OSData *raw = nullptr;
    assert(zeroZone.getCPULimit(peak, 0xFFU, limit, nullptr, &raw) && limit[0] == 130 && limit[3] == 160 && !raw);
    assert(zeroZone.cpuLimitUsesOtherMode(peak));
    // Without one the reading stays for diagnostics and nothing is bound.
    assert(zeroZone.getCPULimit(crossLoad, 0xFFU, limit) && limit[0] == 0 && limit[3] == 55);
    assert(!zeroZone.cpuLimitUsesOtherMode(crossLoad));
    zero.cpuMethod[16][0] = 45;
    assert(zeroZone.getCPULimit(crossLoad, 0xFFU, limit) && limit[0] == 45);

    // The Intel 82TF answers the AMD sPPT getter with a fixed value and has no setter.
    WMI legacy;
    legacy.cpuMethod = {{{{12, {{50, 50, 1, 10, 200}}}}}};
    IdeaWMIGameZone sppt;
    sppt.YWMI = &legacy;
    assert(sppt.getCPULimit(apu, 0xFFU, limit) && limit[0] == 50);
    amdProcessor = false;
    assert(!sppt.getCPULimit(apu, 0xFFU, limit, nullptr, nullptr, &limitStatus) &&
           limitStatus == ReadStatus::unsupported);

    // Super Hotkey 4-byte LE OSData input with 4-byte LE OSData return, and OSNumber fallback.
    WMI hkBuf;
    hkBuf.superHotkeyDataReturn = true;
    IdeaWMIHotkey hk2;
    hk2.YWMI = &hkBuf;
    hk2.processWMI();
    assert(hk2.micMuteLEDSupport && hk2.muteLEDSupport && hkBuf.superHotkeyDataCalls == 2 && hkBuf.superHotkeyNumberCalls == 0);
    WMI hkNumFallback;
    hkNumFallback.superHotkeyRejectDataInput = true;
    IdeaWMIHotkey hk3;
    hk3.YWMI = &hkNumFallback;
    hk3.processWMI();
    assert(hk3.micMuteLEDSupport && hk3.muteLEDSupport && hkNumFallback.superHotkeyDataCalls == 2 && hkNumFallback.superHotkeyNumberCalls == 2);

    // Older firmware reporting unsupported versions must disable writes.
    yoga.micVer = 0; yoga.audioVer = 0;
    hk.processWMI();
    assert(!hk.micMuteLEDSupport && !hk.muteLEDSupport);
    assert(!hk.setMuteLED(true) && !hk.setMicMuteLED(true));
    return 0;
}}
'''
        compiler = shutil.which('g++') or shutil.which('clang++')
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            src = folder / 'wmi_contracts_test.cpp'
            exe = folder / 'wmi_contracts_test.exe'
            src.write_text(harness, encoding='utf-8')
            abi = ['-mno-ms-bitfields'] if sys.platform == 'win32' else []
            build = subprocess.run(
                [compiler, *abi, '-std=c++14', '-Wall', '-Wextra', '-Werror', '-I', str(ROOT), str(src), '-o', str(exe)],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_gamezone_get_thermal_mode_fallback(self):
        gz_src = (ROOT / 'ReYogaSMC/WMI/IdeaWMIGameZone.cpp').read_text(encoding='utf-8')
        get_tm_fn = function(gz_src, 'bool IdeaWMIGameZone::getThermalMode(')
        harness = f'''
#include <cassert>
#include <cstdint>
#include <map>

using UInt8 = uint8_t;
using UInt32 = uint32_t;
{game_zone_constants()}
constexpr UInt32 GAME_ZONE_WMI_GET_SMARTFAN_MODE = 0x2D;
constexpr UInt32 GAME_ZONE_WMI_GET_THERMAL_MODE = 0x37;

struct IdeaWMIGameZone {{
    std::map<UInt32, UInt32> responses;
    bool getGameZoneData(UInt32 query, UInt32 *result) {{
        auto it = responses.find(query);
        if (it == responses.end()) return false;
        *result = it->second;
        return true;
    }}
    bool getThermalMode(UInt32 *result);
}};

{get_tm_fn}

int main() {{
    // Gen 6/7/8: 0x2D returns Balanced (2), 0x37 returns 0.
    IdeaWMIGameZone gen7;
    gen7.responses[GAME_ZONE_WMI_GET_SMARTFAN_MODE] = 2;
    gen7.responses[GAME_ZONE_WMI_GET_THERMAL_MODE] = 0;
    UInt32 mode = 99;
    assert(gen7.getThermalMode(&mode) && mode == 2);

    // Gen 9/10: 0x2D returns 0 (or missing), 0x37 returns Custom (0xFF) or Extreme (0xE0).
    IdeaWMIGameZone gen10Custom;
    gen10Custom.responses[GAME_ZONE_WMI_GET_SMARTFAN_MODE] = 0;
    gen10Custom.responses[GAME_ZONE_WMI_GET_THERMAL_MODE] = 0xFFU;
    assert(gen10Custom.getThermalMode(&mode) && mode == 0xFFU);

    IdeaWMIGameZone gen10Extreme;
    gen10Extreme.responses[GAME_ZONE_WMI_GET_THERMAL_MODE] = 0xE0U;
    assert(gen10Extreme.getThermalMode(&mode) && mode == 0xE0U);

    // Both returning 0 fails closed without clobbering *result.
    IdeaWMIGameZone invalid;
    invalid.responses[GAME_ZONE_WMI_GET_SMARTFAN_MODE] = 0;
    invalid.responses[GAME_ZONE_WMI_GET_THERMAL_MODE] = 0;
    mode = 77;
    assert(!invalid.getThermalMode(&mode) && mode == 77);
    assert(!invalid.getThermalMode(nullptr));
    return 0;
}}
'''
        compiler = shutil.which('g++') or shutil.which('clang++')
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            src = folder / 'gz_thermal_mode_test.cpp'
            exe = folder / 'gz_thermal_mode_test.exe'
            src.write_text(harness, encoding='utf-8')
            abi = ['-mno-ms-bitfields'] if sys.platform == 'win32' else []
            build = subprocess.run(
                [compiler, *abi, '-std=c++14', '-Wall', '-Wextra', '-Werror', str(src), '-o', str(exe)],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_thinkpad_t14_gen1_capability_bits(self):
        # Captured ThinkPad T14 Gen 1 (20S0/20S1, BIOS N2XET44W) values.
        bicg = 0x70  # BIT(5) set -> InhibitCharge supported
        bdsg = 0x700  # BIT(8) set -> ForceDischarge supported
        mmtg = 0x0101  # BIT(16) HDMC clear -> software MMTS supported
        self.assertNotEqual(bicg & (1 << 5), 0)
        self.assertNotEqual(bdsg & (1 << 8), 0)
        self.assertEqual(mmtg & 0x00010000, 0)
        self.assertNotEqual((mmtg | 0x00010000) & 0x00010000, 0)


if __name__ == '__main__':
    unittest.main()
