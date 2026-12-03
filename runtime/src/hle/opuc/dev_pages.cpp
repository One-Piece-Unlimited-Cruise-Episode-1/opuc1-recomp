// Cheats and Debug pages (not in the game), two pause top entries. dev_menu.cpp draws them as the game's text lists;
// this file says what each row shows and what A does, in terms of the game's own state:
//   Cheats > General  Infinite HP / Infinite SP (any lowering of the leader's HP / SP, current or max, refused where
//                     the game writes it: PlayStatus::ApplyValue 804d8bb8 and the HP SetMax store), Always Breakrush
//                     (the leader's CharaBreakRush window held open, CharaBreakRush::Update 8002f30c), Freeze Enemies
//                     (EnemyManager +0xE, what the script EnemyStop(true) writes), No Knockdown (an attack that would
//                     knock the leader down staggers them instead: PlayObjParam::ApplyHitWork 8012e0e0 and
//                     PlayObjDamage::EnterFromHitWork 801273d4).
//   Cheats > Fishing  Max Line, Infinite Line Strength (fishing_pc.cpp, the CharaFishing::Update wrapper).
//   Cheats > Items    the Items page (dev_menu.cpp).
//   Debug > AI        the Enemy AI view (ai_view.cpp).
#include "dev_pages.h"

#include "ai_view.h"
#include "fishing_pc.h"
#include "guest_call.h"
#include "hle_stubs.h"
#include "guest_function_imports.h"
#include "memory.h"
#include "runtime_log.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>

namespace OpucDev {

namespace {

using OpucGuest::Call;

constexpr uint32_t kOn = 0xFFE25A, kOff = 0x9FB4C4;  // ON / OFF colours

bool GuestPtr(uint32_t p) { return (p >= 0x80000000u && p < 0x81800000u) || (p >= 0x90000000u && p < 0x94000000u); }

Row OnOff(std::u16string label, std::u16string desc, bool on, std::function<void(const CpuContext&)> toggle) {
    Row r;
    r.label = std::move(label);
    r.desc = std::move(desc);
    r.value = on ? u"ON" : u"OFF";
    r.rgb = on ? kOn : kOff;
    r.toggle = std::move(toggle);
    return r;
}

Row Open(std::u16string label, std::u16string desc, std::u16string help,
         std::function<std::vector<Row>(const CpuContext&)> rows) {
    Row r;
    r.label = label;
    r.desc = std::move(desc);
    r.open = [label, help, rows] {
        auto p = std::make_shared<Page>();
        p->title = label;
        p->help = help;
        p->rows = rows;
        return p;
    };
    return r;
}

bool g_freeze = false, g_infiniteHp = false, g_infiniteSp = false, g_alwaysBreakRush = false, g_noKnockdown = false;

// --- per frame: Freeze enemies ---------------------------------------------------------------------------------------
// Leader: *(CharaManager (0x8068A18C) + 0x88). PlayObj PO = **(chara + 0x20); status slot PS = **(*(PO + 0x3C) + 0x34);
// PS +0x40 / +0x44 point at the HP / SP PlayStatus (+0 int* current, +4 int* max, +8 int* base max).
constexpr uint32_t kCharaManagerPtr = 0x8068A18C;
constexpr uint32_t kEnemyManagerPtr = 0x8068A1E8;  // +0xE: EnemyStop (CmdEnemyStop 800bb924 writes only that byte)

uint32_t Leader() {
    const uint32_t cm = Memory::Read32(kCharaManagerPtr);
    return GuestPtr(cm) ? Memory::Read32(cm + 0x88) : 0;
}

uint32_t Deref(uint32_t p) { return GuestPtr(p) ? Memory::Read32(p) : 0; }

// The leader's HP (0) or SP (1) PlayStatus, or 0.
uint32_t LeaderStatus(int which) {
    const uint32_t chara = Leader();
    if (!GuestPtr(chara)) return 0;
    const uint32_t po = Deref(Deref(chara + 0x20));
    if (!GuestPtr(po)) return 0;
    const uint32_t ps = Deref(Deref(Deref(po + 0x3C) + 0x34));
    if (!GuestPtr(ps)) return 0;
    const uint32_t st = Deref(ps + 0x40 + 4 * which);
    return GuestPtr(st) && GuestPtr(Deref(st)) && GuestPtr(Deref(st + 4)) ? st : 0;
}

int32_t StatusValue(uint32_t st, int field) { return static_cast<int32_t>(Memory::Read32(Deref(st + 4 * field))); }

bool g_wasFreeze = false;

std::vector<Row> GeneralRows(const CpuContext&) {
    std::vector<Row> rows;
    rows.push_back(OnOff(u"Infinite HP", u"Your HP never goes down.", g_infiniteHp,
                         [](const CpuContext&) { g_infiniteHp = !g_infiniteHp; }));
    rows.push_back(OnOff(u"Infinite SP", u"Your SP never goes down.", g_infiniteSp,
                         [](const CpuContext&) { g_infiniteSp = !g_infiniteSp; }));
    rows.push_back(OnOff(u"Always Breakrush", u"Break Rush is always active.", g_alwaysBreakRush,
                         [](const CpuContext&) { g_alwaysBreakRush = !g_alwaysBreakRush; }));
    rows.push_back(OnOff(u"No Knockdown", u"Attacks never knock you down.", g_noKnockdown,
                         [](const CpuContext&) { g_noKnockdown = !g_noKnockdown; }));
    rows.push_back(OnOff(u"Freeze Enemies", u"Enemies stop where they are.", g_freeze,
                         [](const CpuContext&) { g_freeze = !g_freeze; if (!g_freeze) Tick(); }));
    return rows;
}

std::vector<Row> FishingRows(const CpuContext&) {
    OpucFishing::DevSwitches& d = OpucFishing::Dev();
    std::vector<Row> rows;
    rows.push_back(OnOff(u"Max Line", u"Every fishing line has the longest length.", d.maxLine,
                         [](const CpuContext&) { auto& v = OpucFishing::Dev().maxLine; v = !v; }));
    rows.push_back(OnOff(u"Infinite Line Strength", u"The line never breaks or weakens while you reel in a fish.",
                         d.infiniteLineStrength,
                         [](const CpuContext&) { auto& v = OpucFishing::Dev().infiniteLineStrength; v = !v; }));
    return rows;
}

std::vector<Row> CheatsRows(const CpuContext&) {
    std::vector<Row> rows;
    rows.push_back(Open(u"General", u"HP, SP, Break Rush, knockdowns and enemies.", u"A: switch", GeneralRows));
    rows.push_back(Open(u"Fishing", u"Fishing line length and strength.", u"A: switch", FishingRows));
    Row items;
    items.label = u"Items";
    items.desc = u"Add any item to your bag.";
    items.items = true;
    rows.push_back(items);
    return rows;
}

std::vector<Row> DebugRows(const CpuContext&) {
    std::vector<Row> rows;
    Row r;
    r.label = u"AI";
    r.desc = u"Show what each enemy’s AI sees and decides.";
    r.value = OpucAiView::Get().view ? u"ON" : u"OFF";
    r.rgb = OpucAiView::Get().view ? kOn : kOff;
    r.open = OpucAiView::AiPage;
    rows.push_back(r);
    return rows;
}

}  // namespace

std::shared_ptr<Page> CheatsPage() {
    auto p = std::make_shared<Page>();
    p->title = u"Cheats";
    p->help = u"A: open";
    p->rows = CheatsRows;
    return p;
}

std::shared_ptr<Page> DebugPage() {
    auto p = std::make_shared<Page>();
    p->title = u"Debug";
    p->help = u"A: open";
    p->rows = DebugRows;
    return p;
}

bool InfiniteHp() { return g_infiniteHp; }
bool InfiniteSp() { return g_infiniteSp; }

// Test helpers. OPUC_TEST_INFINITE="hp,sp,breakrush,maxline,linestrength" switches those cheats on at start.
// OPUC_TEST_STATUS_HIT=<frames>: that many field camera frames in, the leader's gauges get the game's own calls once,
// AddCurrent(HP, -30), SetMax(HP, max / 2), AddCurrent(SP, -40), AddMax(SP, -50), with the values logged before and
// after.
void TestInit() {
    static bool done = false;
    if (done) return;
    done = true;
    if (const char* e = std::getenv("OPUC_TEST_INFINITE")) {
        g_infiniteHp = std::strstr(e, "hp") != nullptr;
        g_infiniteSp = std::strstr(e, "sp") != nullptr;
        g_alwaysBreakRush = std::strstr(e, "breakrush") != nullptr;
        g_noKnockdown = std::strstr(e, "noknockdown") != nullptr;
        OpucFishing::Dev().maxLine = std::strstr(e, "maxline") != nullptr;
        OpucFishing::Dev().infiniteLineStrength = std::strstr(e, "linestrength") != nullptr;
        RT_LOG(RT_TAG_HLE) << "[opuc] test: Infinite HP " << g_infiniteHp << ", Infinite SP " << g_infiniteSp
                           << ", Always Breakrush " << g_alwaysBreakRush << ", No Knockdown " << g_noKnockdown << ", Max Line " << OpucFishing::Dev().maxLine
                           << ", Infinite Line Strength " << OpucFishing::Dev().infiniteLineStrength << std::endl;
    }
}

void TestKnockdown(const CpuContext& c);

void TestFieldFrame(const CpuContext& c) {
    TestKnockdown(c);
    static int frames = -1;
    static const char* e = std::getenv("OPUC_TEST_STATUS_HIT");
    if (!e) return;
    if (frames < 0) frames = std::atoi(e);
    if (frames == 0 || --frames != 0) return;
    const uint32_t hp = LeaderStatus(0), sp = LeaderStatus(1);
    if (!hp || !sp) { frames = 1; return; }
    auto line = [&](const char* when) {
        RT_LOG(RT_TAG_HLE) << "[opuc] test: status hit " << when << ": HP " << StatusValue(hp, 0) << "/" << StatusValue(hp, 1)
                           << " SP " << StatusValue(sp, 0) << "/" << StatusValue(sp, 1) << std::endl;
    };
    line("before");
    Call(c, 0x804D8DEC, {hp, static_cast<uint32_t>(-30), 0});               // PlayStatus::AddCurrent
    Call(c, 0x804D8A84, {hp, static_cast<uint32_t>(StatusValue(hp, 1) / 2)}); // PlayStatus::SetMax
    Call(c, 0x804D8DEC, {sp, static_cast<uint32_t>(-40), 0});
    Call(c, 0x804D8B0C, {sp, static_cast<uint32_t>(-50), 0});               // PlayStatus::AddMax
    line("after");
}

void TraceKnockdownState();

void Tick() {
    TestInit();
    TraceKnockdownState();
    // Freeze enemies: EnemyManager +0xE as EnemyStop(true / false) writes it; held each frame while on, so a script's
    // EnemyStop(false) does not undo it.
    const uint32_t em = Memory::Read32(kEnemyManagerPtr);
    if (GuestPtr(em)) {
        if (g_freeze) Memory::Write8(em + 0xE, 1);
        else if (g_wasFreeze) Memory::Write8(em + 0xE, 0);
    }
    if (g_freeze != g_wasFreeze)
        RT_LOG(RT_TAG_HLE) << "[opuc] dev menu: EnemyStop byte " << (GuestPtr(em) ? int(Memory::Read8(em + 0xE)) : -1) << std::endl;
    g_wasFreeze = g_freeze;
}

}  // namespace OpucDev

// Infinite HP / Infinite SP. PlayStatus::ApplyValue(self r3, int* slot r4, int* limit r5, flags* r6, notify r7,
// new absolute value r8, options r9) 804d8bb8 writes every status value: SetCurrent 804d8da0 (and through it
// AddCurrent / AddCurrentB / SetCurrentThunk / IncCurrent: hits, status ticks, ring-out falls, evade and skill costs,
// script natives), AddMax 804d8b0c (the SP max a C+A / C+shake spends, then current), RestoreFull and SetMax call it
// (vault entities/player-locomotion). slot == *(self + 4) is the max, *(self + 0) the current value. For the leader's
// HP / SP a lower request becomes the old value (no decrease flag, no OnDecrease callback), and a value the clamp to
// the limit still lowered is put back after the call. The HP gauge's SetMax 804d8a84 stores *max directly (flag 0x20
// clear) and is refused there. Before 2026-11-28 Infinite SP refilled SP current once a frame, so AddMax still took
// the SP max down and each special move left less, and Invincible refused only SetCurrent.
namespace {
int LeaderGauge(uint32_t self) {
    if (self == OpucDev::LeaderStatus(0)) return 0;
    if (self == OpucDev::LeaderStatus(1)) return 1;
    return -1;
}
bool KeepGauge(int which) { return which == 0 ? OpucDev::InfiniteHp() : which == 1 && OpucDev::InfiniteSp(); }
}  // namespace

extern "C" void OpucDev_PlayStatusApplyValue(CpuContext* ctx) {
    static const bool trace = std::getenv("OPUC_TRACE_HP") != nullptr;
    const uint32_t self = ctx->gpr[3], slot = ctx->gpr[4];
    const int which = (OpucDev::InfiniteHp() || OpucDev::InfiniteSp() || trace) ? LeaderGauge(self) : -1;
    if (which < 0 || !OpucDev::GuestPtr(slot)) {
        GuestFunctions::NextTranslation(0x804D8BB8)(ctx);
        return;
    }
    const bool keep = KeepGauge(which);
    const bool isMax = slot == Memory::Read32(self + 4);
    const int32_t old = static_cast<int32_t>(Memory::Read32(slot));
    const int32_t want = static_cast<int32_t>(ctx->gpr[8]);
    if (keep && want < old) ctx->gpr[8] = static_cast<uint32_t>(old);
    GuestFunctions::NextTranslation(0x804D8BB8)(ctx);
    int32_t now = static_cast<int32_t>(Memory::Read32(slot));
    if (keep && now < old) {
        Memory::Write32(slot, static_cast<uint32_t>(old));
        now = old;
    }
    if (trace && want < old)
        RT_LOG(RT_TAG_HLE) << "[opuc] dev menu: leader " << (which ? "SP" : "HP") << (isMax ? " max " : " ") << old
                           << " -> " << want
                           << (keep && want < old ? (which ? " refused (Infinite SP)" : " refused (Infinite HP)") : "")
                           << ", now " << now << std::endl;
}
REGISTER_NATIVE_WRAPPER_AS(0x804D8BB8, OpucDev_PlayStatusApplyValue, "OpucDev_PlayStatusApplyValue");

// PlayStatus::SetMax(self r3, value r4) 804d8a84: with flag 0x20 clear (the HP gauge) it stores *max = value without
// ApplyValue (CharaSetHp / CharaSetSp script modes, the form teardown halving).
extern "C" void OpucDev_PlayStatusSetMax(CpuContext* ctx) {
    const uint32_t self = ctx->gpr[3];
    const int which = (OpucDev::InfiniteHp() || OpucDev::InfiniteSp()) ? LeaderGauge(self) : -1;
    if (which >= 0 && KeepGauge(which)) {
        const uint32_t maxPtr = Memory::Read32(self + 4);
        if (OpucDev::GuestPtr(maxPtr)) {
            const int32_t old = static_cast<int32_t>(Memory::Read32(maxPtr));
            if (static_cast<int32_t>(ctx->gpr[4]) < old) {
                if (std::getenv("OPUC_TRACE_HP"))
                    RT_LOG(RT_TAG_HLE) << "[opuc] dev menu: leader " << (which ? "SP" : "HP") << " SetMax " << old
                                       << " -> " << static_cast<int32_t>(ctx->gpr[4]) << " refused" << std::endl;
                ctx->gpr[4] = static_cast<uint32_t>(old);
            }
        }
    }
    GuestFunctions::NextTranslation(0x804D8A84)(ctx);
}
REGISTER_NATIVE_WRAPPER_AS(0x804D8A84, OpucDev_PlayStatusSetMax, "OpucDev_PlayStatusSetMax");

// Always Breakrush. CharaBreakRush::Update(self r3) 8002f30c runs every tick for each CharaObj's CharaBreakRush
// (CharaObj +0x1630; the leader is *(CharaManager + 0x88), as script BossStart 800b63a4 reads it). For the leader's,
// with the switch on and the object enabled (+6), the window is opened the way OnSkillHit 8002ee20 opens it when the
// last command lands (nRemaining +0x14 = 0, msLimit +0x64 = max(msLimit, 0), msResetCooldown +0x18 =
// CharaBaseData +0xA8, msActive +0x68 = msActiveDuration +0x6C, nBlinkStepsLeft +0x78 = 4, msBlinkStep +0x70 =
// duration / 5, then AquaDesignerBreakRush::StartBreak 801a16d0(pHud +0x8C)), without the hit effect; while it is open
// msActive, the blink steps and the reset cooldown are put back each tick, so it never closes, blinks or re-rolls.
// CheckBreakHit 8002f164 answers 1 for every hit while msActive > 0 (no target cap on that path). A re-roll from
// elsewhere (a knock-down, ring-out exit) closes it and the next tick opens it again. Switched off, the window and the
// cooldown run out as after a normal Break Rush.
extern "C" void OpucDev_BreakRushUpdate(CpuContext* ctx) {
    const uint32_t self = ctx->gpr[3];
    const uint32_t leader = OpucDev::Leader();
    if (OpucDev::g_alwaysBreakRush && OpucDev::GuestPtr(leader) && self == leader + 0x1630 && Memory::Read8(self + 6)) {
        const int32_t dur = static_cast<int32_t>(Memory::Read32(self + 0x6C));
        const uint32_t base = Memory::Read32(0x8068A190);  // CharaBaseData holder (r13 - 0x5D10)
        const uint32_t data = OpucDev::GuestPtr(base) ? Memory::Read32(base + 0xC) : 0;
        const int32_t cooldown = OpucDev::GuestPtr(data) ? static_cast<int32_t>(Memory::Read32(data + 0xA8)) : 10000;
        if (dur > 0) {
            if (static_cast<int32_t>(Memory::Read32(self + 0x68)) <= 0) {
                Memory::Write32(self + 0x14, 0);
                if (static_cast<int32_t>(Memory::Read32(self + 0x64)) < 0) Memory::Write32(self + 0x64, 0);
                Memory::Write32(self + 0x18, static_cast<uint32_t>(cooldown));
                Memory::Write32(self + 0x68, static_cast<uint32_t>(dur));
                Memory::Write32(self + 0x78, 4);
                Memory::Write32(self + 0x70, static_cast<uint32_t>(dur / 5));
                const uint32_t hud = Memory::Read32(self + 0x8C);
                if (OpucDev::GuestPtr(hud)) OpucGuest::Call(*ctx, 0x801A16D0, {hud});
                RT_LOG(RT_TAG_HLE) << "[opuc] dev menu: always breakrush: window opened (" << dur << " ms, hud "
                                   << (OpucDev::GuestPtr(hud) ? "yes" : "no") << ")" << std::endl;
            } else {
                Memory::Write32(self + 0x68, static_cast<uint32_t>(dur));
                Memory::Write32(self + 0x78, 4);
                Memory::Write32(self + 0x18, static_cast<uint32_t>(cooldown));
            }
        }
    }
    GuestFunctions::NextTranslation(0x8002F30C)(ctx);
    // OPUC_TRACE_BREAKRUSH=1: the leader's window every 300 ticks (msActive, msResetCooldown, nRemaining).
    static const bool trace = std::getenv("OPUC_TRACE_BREAKRUSH") != nullptr;
    static int ticks = 0;
    if (trace && OpucDev::GuestPtr(leader) && self == leader + 0x1630 && (++ticks % 300) == 1)
        RT_LOG(RT_TAG_HLE) << "[opuc] breakrush: enabled " << int(Memory::Read8(self + 6)) << " msActive "
                           << static_cast<int32_t>(Memory::Read32(self + 0x68)) << " cooldown "
                           << static_cast<int32_t>(Memory::Read32(self + 0x18)) << " remaining "
                           << static_cast<int32_t>(Memory::Read32(self + 0x14)) << " count "
                           << static_cast<int32_t>(Memory::Read32(self + 0x8)) << std::endl;
}
REGISTER_NATIVE_WRAPPER_AS(0x8002F30C, OpucDev_BreakRushUpdate, "OpucDev_BreakRushUpdate");

// OPUC_TRACE_BREAKRUSH=1: CharaBreakRush::CheckBreakHit(self, slot, target) 8002f164 for the leader's object, with its
// answer (1 = the hit takes the break attribute) and msActive.
extern "C" void OpucDev_BreakRushCheckBreakHit(CpuContext* ctx) {
    static const bool trace = std::getenv("OPUC_TRACE_BREAKRUSH") != nullptr;
    const uint32_t self = ctx->gpr[3], slot = ctx->gpr[4], target = ctx->gpr[5];
    GuestFunctions::NextTranslation(0x8002F164)(ctx);
    const uint32_t leader = OpucDev::Leader();
    if (trace && OpucDev::GuestPtr(leader) && self == leader + 0x1630)
        RT_LOG(RT_TAG_HLE) << "[opuc] breakrush: CheckBreakHit slot " << slot << " target 0x" << std::hex << target
                           << std::dec << " -> " << ctx->gpr[3] << " (msActive "
                           << static_cast<int32_t>(Memory::Read32(self + 0x68)) << ")" << std::endl;
}
REGISTER_NATIVE_WRAPPER_AS(0x8002F164, OpucDev_BreakRushCheckBreakHit, "OpucDev_BreakRushCheckBreakHit");

// No Knockdown. An attack reaches the leader as their PlayObjHitWork (*(*(chara + 0x34)) + 0x4C: +0 pending, +1 has
// velocity, +4 flags, +8 HP damage, +0xE reaction kind, +0x14..+0x1C knockback v, +0x30 damage scale), filled by
// BuildHitWorkFromAtkAttr 8012cf24 and applied once a tick by PlayObj::TickHitWork 801482f8 ->
// PlayObjParam::ApplyHitWork(hw r3, chara r4) 8012e0e0: HP first, then the knockback velocity, then
// PlayObjDamage::EnterFromHitWork(damage = chara +0x30 r3, hw r4) 801273d4, which picks the damage state from the kind.
// Kinds 3..10, 13, 15, 20, 21 (and 1, 2, 22 while airborne: PhysBody +0xF9 == 0, body = *(*(chara + 0x14))) lead to
// a launch / blow / land-down and the get-up state 0xB (UpdateGetUp 8012be50), whose first tick re-rolls the
// Break Rush list (event 5 -> CharaBreakRush::RollSequence 8002e984). With the switch on, for the leader and a hit
// that leaves HP above 0:
//   - ApplyHitWork: a knockdown kind gets the knockback the game gives a heavy defender (PlayObj +0x40 & 0x800 in
//     BuildHitWorkFromAtkAttr): v = (0, 0, -4), and flag 0x8000000 (lift into the air before the reaction) cleared.
//   - EnterFromHitWork, only inside that ApplyHitWork or the pre-reaction re-entry (hw = damage +0x84): the kind becomes
//     1 (stagger dm00) on the ground, or 0x0B (no reaction, the default case) in the air. ApplyHitWork's status loop
//     can still turn the kind into 20 / 21 after the first wrap, so the kind is checked here.
// A lethal hit, script CharaForceDown 800a81f4 (kind 8, direct call), the grab release and the KO fallback in
// PlayObjDamage::Update are left as they are. OPUC_TRACE_KNOCKDOWN=1 logs the leader's hits, rewrites, damage-state
// changes and Break Rush re-rolls; OPUC_TEST_KNOCKDOWN=<frames>[,<period>] queues a launch hit (kind 4, v (0, 15, -5),
// no damage) on the leader that many field frames in, then every <period> frames (default 600).
namespace {
bool g_leaderApply = false;
bool TraceKnockdown() {
    static const bool on = std::getenv("OPUC_TRACE_KNOCKDOWN") != nullptr;
    return on;
}
bool KnockdownKind(uint32_t kind, bool air) {
    switch (kind) {
        case 3: case 4: case 5: case 6: case 7: case 8: case 9: case 10: case 13: case 15: case 20: case 21: return true;
        case 1: case 2: case 22: return air;
        default: return false;
    }
}
bool Airborne(uint32_t chara) {
    const uint32_t body = OpucDev::Deref(OpucDev::Deref(chara + 0x14));
    return OpucDev::GuestPtr(body) && Memory::Read8(body + 0xF9) == 0;
}
uint32_t LeaderHitWork(uint32_t chara) {
    const uint32_t param = OpucDev::Deref(OpucDev::Deref(chara + 0x34));
    return OpucDev::GuestPtr(param) ? param + 0x4C : 0;
}
int32_t LeaderHp() {
    const uint32_t hp = OpucDev::LeaderStatus(0);
    return hp ? OpucDev::StatusValue(hp, 0) : 0;
}
}  // namespace

namespace OpucDev {
void TraceKnockdownState() {
    if (!TraceKnockdown()) return;
    static uint32_t last = 0xFFFFFFFF;
    const uint32_t leader = Leader();
    const uint32_t dmg = GuestPtr(leader) ? Deref(leader + 0x30) : 0;
    if (!GuestPtr(dmg)) return;
    const uint32_t state = Memory::Read32(dmg + 0x78);
    if (state == last) return;
    RT_LOG(RT_TAG_HLE) << "[opuc] knockdown: leader damage state " << static_cast<int32_t>(last) << " -> 0x" << std::hex
                       << state << std::dec << " (HP " << LeaderHp() << ")" << std::endl;
    last = state;
}

void TestKnockdown(const CpuContext&) {
    static const char* e = std::getenv("OPUC_TEST_KNOCKDOWN");
    if (!e) return;
    static int first = -1, period = 600, frame = 0;
    if (first < 0) {
        first = std::atoi(e);
        if (const char* comma = std::strchr(e, ',')) period = std::max(60, std::atoi(comma + 1));
    }
    ++frame;
    if (frame < first || (frame - first) % period != 0) return;
    const uint32_t leader = Leader();
    const uint32_t hw = GuestPtr(leader) ? LeaderHitWork(leader) : 0;
    if (!hw || Memory::Read8(hw)) return;
    Memory::Write32(hw + 4, 0);
    Memory::Write16(hw + 8, 0);
    Memory::Write16(hw + 0xA, 0);
    Memory::Write16(hw + 0xC, 0);
    Memory::Write8(hw + 0xE, 4);
    Memory::Write8(hw + 0x11, 0);
    Memory::Write8(hw + 0x12, 0);
    Memory::WriteFloat32(hw + 0x14, 0.0f);
    Memory::WriteFloat32(hw + 0x18, 15.0f);
    Memory::WriteFloat32(hw + 0x1C, -5.0f);
    if (Memory::ReadFloat32(hw + 0x30) == 0.0f) Memory::WriteFloat32(hw + 0x30, 1.0f);
    Memory::Write8(hw + 1, 1);
    Memory::Write8(hw + 0, 1);
    RT_LOG(RT_TAG_HLE) << "[opuc] test: queued a launch hit (kind 4) on the leader at field frame " << frame
                       << ", No Knockdown " << g_noKnockdown << ", airborne " << Airborne(leader) << std::endl;
}
}  // namespace OpucDev

extern "C" void OpucDev_ApplyHitWork(CpuContext* ctx) {
    const uint32_t hw = ctx->gpr[3], chara = ctx->gpr[4];
    const uint32_t leader = OpucDev::Leader();
    if (!(OpucDev::g_noKnockdown || TraceKnockdown()) || !OpucDev::GuestPtr(leader) || chara != leader ||
        !OpucDev::GuestPtr(hw) || !Memory::Read8(hw)) {
        GuestFunctions::NextTranslation(0x8012E0E0)(ctx);
        return;
    }
    const uint32_t kind = Memory::Read8(hw + 0xE);
    const bool air = Airborne(leader);
    const float damage = static_cast<float>(static_cast<int16_t>(Memory::Read16(hw + 8))) * Memory::ReadFloat32(hw + 0x30);
    const bool lethal = !OpucDev::InfiniteHp() && static_cast<float>(LeaderHp()) <= damage;
    if (TraceKnockdown())
        RT_LOG(RT_TAG_HLE) << "[opuc] knockdown: leader hit kind " << kind << " damage " << damage << " HP " << LeaderHp()
                           << " v (" << Memory::ReadFloat32(hw + 0x14) << ", " << Memory::ReadFloat32(hw + 0x18) << ", "
                           << Memory::ReadFloat32(hw + 0x1C) << ") flags 0x" << std::hex << Memory::Read32(hw + 4)
                           << std::dec << (air ? " airborne" : " grounded") << (lethal ? " lethal" : "") << std::endl;
    if (OpucDev::g_noKnockdown) {
        if (!lethal && KnockdownKind(kind, false)) {
            Memory::WriteFloat32(hw + 0x14, 0.0f);
            Memory::WriteFloat32(hw + 0x18, 0.0f);
            Memory::WriteFloat32(hw + 0x1C, -4.0f);
            Memory::Write32(hw + 4, Memory::Read32(hw + 4) & ~0x8000000u);
        }
        g_leaderApply = true;
    }
    GuestFunctions::NextTranslation(0x8012E0E0)(ctx);
    g_leaderApply = false;
}
REGISTER_NATIVE_WRAPPER_AS(0x8012E0E0, OpucDev_ApplyHitWork, "OpucDev_ApplyHitWork");

extern "C" void OpucDev_EnterFromHitWork(CpuContext* ctx) {
    const uint32_t dmg = ctx->gpr[3], hw = ctx->gpr[4];
    const uint32_t leader = OpucDev::Leader();
    const bool mine = (OpucDev::g_noKnockdown || TraceKnockdown()) && OpucDev::GuestPtr(leader) &&
                      dmg == OpucDev::Deref(leader + 0x30) && OpucDev::GuestPtr(hw);
    if (mine && OpucDev::g_noKnockdown && (g_leaderApply || hw == dmg + 0x84)) {
        const uint32_t kind = Memory::Read8(hw + 0xE);
        const bool air = Airborne(leader);
        if (LeaderHp() > 0 && KnockdownKind(kind, air)) {
            const uint8_t to = air ? 0x0B : 1;
            Memory::Write8(hw + 0xE, to);
            RT_LOG(RT_TAG_HLE) << "[opuc] knockdown: No Knockdown: leader kind " << kind << " -> " << int(to)
                               << (air ? " (airborne: no reaction)" : " (stagger)") << std::endl;
        }
    }
    GuestFunctions::NextTranslation(0x801273D4)(ctx);
    if (mine && TraceKnockdown())
        RT_LOG(RT_TAG_HLE) << "[opuc] knockdown: EnterFromHitWork kind " << int(Memory::Read8(hw + 0xE)) << " -> state 0x"
                           << std::hex << Memory::Read32(dmg + 0x78) << std::dec << " (returned " << ctx->gpr[3] << ")"
                           << std::endl;
}
REGISTER_NATIVE_WRAPPER_AS(0x801273D4, OpucDev_EnterFromHitWork, "OpucDev_EnterFromHitWork");

// OPUC_TRACE_KNOCKDOWN=1: CharaBreakRush::RollSequence(self r3) 8002e984 for the leader's object (CharaObj +0x1630).
extern "C" void OpucDev_BreakRushRollSequence(CpuContext* ctx) {
    const uint32_t self = ctx->gpr[3];
    const uint32_t leader = OpucDev::Leader();
    if (TraceKnockdown() && OpucDev::GuestPtr(leader) && self == leader + 0x1630)
        RT_LOG(RT_TAG_HLE) << "[opuc] knockdown: leader Break Rush list re-rolled (RollSequence)" << std::endl;
    GuestFunctions::NextTranslation(0x8002E984)(ctx);
}
REGISTER_NATIVE_WRAPPER_AS(0x8002E984, OpucDev_BreakRushRollSequence, "OpucDev_BreakRushRollSequence");

// RandMT::NextU32 803b4a70: the Enemy AI view reads each roll (ai_view.cpp).
extern "C" void OpucDev_RandNextU32(CpuContext* ctx) {
    GuestFunctions::NextTranslation(0x803B4A70)(ctx);
    OpucAiView::OnRand(ctx->gpr[3]);
}
REGISTER_NATIVE_WRAPPER_AS(0x803B4A70, OpucDev_RandNextU32, "OpucDev_RandNextU32");

// The overlay (settings_overlay.cpp, ImGui thread): the Enemy AI view panels.
void OpucDev_DrawOverlays() { OpucAiView::DrawPanels(); }
