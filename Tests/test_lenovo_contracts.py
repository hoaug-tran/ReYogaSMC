"""Execute production IdeaVPC KBLC/AlwaysOnUSB and IdeaWMI OtherMode/SuperHotkey contracts."""
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import function, kernel_sources
except ImportError:
    from source_tools import function, kernel_sources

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
            build = subprocess.run([compiler, *abi, '-std=c++14', '-Wall', '-Wextra', '-Werror',
                                    str(src), '-o', str(exe)], capture_output=True, text=True, timeout=30)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_other_mode_capdata00_and_super_hotkey_wmi(self):
        wmi_src = (ROOT / 'ReYogaSMC/WMI/IdeaWMI.cpp').read_text(encoding='utf-8')
        wmi_hdr = (ROOT / 'ReYogaSMC/WMI/IdeaWMI.hpp').read_text(encoding='utf-8')
        cache_struct = function(wmi_hdr, 'struct LenovoOtherModeCache')
        constants = wmi_src.split('namespace {', 1)[1].split('bool capData00HasReadableAttr(', 1)[0]
        cap_fn = function(wmi_src, 'bool capData00HasReadableAttr(')
        eval_fn = function(wmi_src, 'bool evaluateOtherModeAttr(')
        rpm_fn = function(wmi_src, 'bool queryLenovoOtherModeFanRPM(')
        temp_fn = function(wmi_src, 'bool queryLenovoOtherModeTemperature(')
        hk_reg = function(wmi_src, 'const char *IdeaWMIHotkey::registerEvent(')
        hk_ev = function(wmi_src, 'void IdeaWMIHotkey::ACPIEvent(')
        hk_consume = function(wmi_src, 'bool IdeaWMIHotkey::consumeThermalRefresh(')
        hk_proc = function(wmi_src, 'void IdeaWMIHotkey::processWMI(')
        hk_mute = function(wmi_src, 'bool IdeaWMIHotkey::setMuteLED(')
        hk_mic = function(wmi_src, 'bool IdeaWMIHotkey::setMicMuteLED(')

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
#define LENOVO_OTHER_MODE_METHOD "dc2a8805-3a8c-41ba-a6f7-092e0089cd3b"
#define LENOVO_CAPDATA00_DATA "362a3afe-3d96-4665-8530-96dad5bb300e"
#define LENOVO_SUPER_HOTKEY_METHOD "ce6c0974-0407-4f50-88ba-4fc3b6559ad8"
#define LENOVO_FN_KEYS_WMI_EVENT "8fc0de0c-b4e4-43fd-b0f3-8871711c1294"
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

{cache_struct};

struct WMI {{
    struct CapRec {{ UInt32 id; UInt32 sup; }};
    bool hasOther{{true}};
    std::vector<CapRec> caps;
    std::map<UInt32, UInt32> attrValues;
    bool useDataBlob{{false}};
    UInt32 micVer{{25}}, audioVer{{27}};
    UInt32 nextEventCode{{0x3d}};
    std::vector<std::vector<UInt8>> hotkeyPayloads;
    bool hasMethod(const char *guid) const {{ return hasOther && !strcmp(guid, LENOVO_OTHER_MODE_METHOD); }}
    UInt8 getInstanceCount(const char *) const {{ return static_cast<UInt8>(caps.size()); }}
    IOReturn queryBlock(const char *, UInt32 instance, OSObject **out, bool) {{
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
        if (!strcmp(guid, LENOVO_OTHER_MODE_METHOD) && methodId == 17 && num) {{
            auto it = attrValues.find(num->unsigned32BitValue());
            if (it != attrValues.end()) {{ *result = it->second; return kIOReturnSuccess; }}
        }}
        if (!strcmp(guid, LENOVO_SUPER_HOTKEY_METHOD) && methodId == 1 && num) {{
            if (num->unsigned32BitValue() == 20) {{ *result = micVer; return kIOReturnSuccess; }}
            if (num->unsigned32BitValue() == 26) {{ *result = audioVer; return kIOReturnSuccess; }}
        }}
        return kIOReturnError;
    }}
    IOReturn evaluateMethod(const char *guid, UInt8, UInt32 methodId, OSObject **, OSObject *input, bool) {{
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
{cap_fn}
{eval_fn}
}}
{rpm_fn}
{temp_fn}

struct ReYogaWMI {{
    UInt32 superEventCount{{0}};
    virtual void ACPIEvent(UInt32) {{ ++superEventCount; }}
}};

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

    // 4. Super Hotkey version probe (20->25, 26->27), LED payloads (4/5, 1/2), and 8fc0de0c Fn+Q event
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
    hk.ACPIEvent(0xD9);
    assert(hk.superEventCount == 1);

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
            build = subprocess.run([compiler, *abi, '-std=c++14', '-Wall', '-Wextra', '-Werror',
                                    str(src), '-o', str(exe)], capture_output=True, text=True, timeout=30)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == '__main__':
    unittest.main()
