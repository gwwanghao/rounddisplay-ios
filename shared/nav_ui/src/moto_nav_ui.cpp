#include "moto_nav_ui.h"
#include "map_camera.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <limits>
#include <type_traits>

#include "lvgl.h"
#include "src/misc/cache/instance/lv_image_cache.h"
// The compositor clears exactly the areas LVGL invalidated on the overlay
// display before letting LVGL redraw them.
#include "src/display/lv_display_private.h"

LV_FONT_DECLARE(moto_font_nav_16);
LV_FONT_DECLARE(lv_font_source_han_sans_sc_16_cjk);
LV_FONT_DECLARE(moto_font_road_24);
LV_FONT_DECLARE(moto_font_distance_102);
LV_FONT_DECLARE(moto_font_unit_30);

namespace {

// Navigation compositor, defined next to the map rasteriser.
void compositor_start();
void compositor_stop();
bool compositor_init();
bool compositor_running();

constexpr lv_color_t kBlack = LV_COLOR_MAKE(0x05, 0x06, 0x07);
constexpr lv_color_t kWhite = LV_COLOR_MAKE(0xF3, 0xF4, 0xEF);
constexpr lv_color_t kIce = LV_COLOR_MAKE(0xB8, 0xED, 0xF5);
constexpr lv_color_t kGraphite = LV_COLOR_MAKE(0x30, 0x35, 0x39);
// Real surrounding roads need to remain legible on the AMOLED's true-black
// background.  LV_OPA_70 is 70/255 (not 70 percent), which made the previous
// road layer effectively disappear on the physical display.
constexpr lv_color_t kRoadGray = LV_COLOR_MAKE(0x42, 0x47, 0x4B);
constexpr lv_color_t kRoadMajor = LV_COLOR_MAKE(0x62, 0x69, 0x6D);
constexpr lv_color_t kRoadMinor = LV_COLOR_MAKE(0x2B, 0x30, 0x33);
constexpr lv_color_t kBuildingGray = LV_COLOR_MAKE(0x38, 0x3D, 0x40);
constexpr lv_color_t kBuildingFill = LV_COLOR_MAKE(0x1D, 0x22, 0x25);
constexpr lv_color_t kBuildingLandmarkFill = LV_COLOR_MAKE(0x2B, 0x33, 0x36);
constexpr lv_color_t kBuildingLandmark = LV_COLOR_MAKE(0x38, 0x40, 0x44);
constexpr lv_color_t kQuiet = LV_COLOR_MAKE(0x78, 0x7E, 0x7F);
constexpr lv_color_t kSoft = LV_COLOR_MAKE(0xAE, 0xB2, 0xB0);
constexpr lv_color_t kAmber = LV_COLOR_MAKE(0xE6, 0xC8, 0x4F);
constexpr lv_color_t kRed = LV_COLOR_MAKE(0xFF, 0x4B, 0x43);
constexpr lv_color_t kGreen = LV_COLOR_MAKE(0x69, 0xD4, 0x94);

// Theme-dependent ink used by custom draw callbacks (maneuver glyph, lane
// arrows). Updated by apply_navigation_theme() before the page is redrawn.
lv_color_t nav_ink = kWhite;
lv_color_t nav_ink_dim = kQuiet;
// Recommended-lane highlight. Reuses the route accent so each style keeps a
// single visual language (amber, cyan, magenta, neon green...).
lv_color_t nav_ink_accent = kWhite;
// Map-layer inks refreshed with the phone palette. Geometry updates run on
// every scene change, so they must not fall back to the fixed grays.
lv_color_t nav_map_road = kRoadGray;
lv_color_t nav_map_land = kBuildingGray;
// Route inks and the map visibility flag are read by the single map surface
// draw callback. Keeping them in module scope lets the map be one LVGL object
// instead of dozens of per-polyline objects.
lv_color_t nav_route_ink = kWhite;
lv_color_t nav_route_shadow_ink = kGraphite;
bool nav_map_visible = true;

#ifdef ESP_PLATFORM
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
std::uint64_t prof_us[8];
[[maybe_unused]] std::uint32_t prof_frames;
std::uint32_t prof_map_renders;
[[maybe_unused]] std::int64_t prof_last_log;
inline std::int64_t prof_now() { return esp_timer_get_time(); }
#define PROF_T0() std::int64_t _prof_t0 = prof_now()
#define PROF_ADD(slot) prof_us[slot] += static_cast<std::uint64_t>(prof_now() - _prof_t0)
#define PROF_SLOT(slot) prof_now() - _prof_t0; (void)0
#else
#define PROF_T0() ((void)0)
#define PROF_ADD(slot) ((void)0)
#endif
// The bundled moto_font_nav_16 only carries ~100 curated CJK glyphs; any other
// codepoint (street names from the phone, 时/限/剩/余 ...) renders as a box.
// Chain LVGL's comprehensive Source Han Sans SC 16 CJK font as the fallback so
// every CJK character resolves, while digits keep the curated Latin glyphs.
static lv_font_t nav_cjk_font;
static bool nav_cjk_font_ready = false;
static const lv_font_t *ensure_nav_cjk_font() {
    if(!nav_cjk_font_ready) {
        nav_cjk_font = moto_font_nav_16;
        nav_cjk_font.fallback = &lv_font_source_han_sans_sc_16_cjk;
        nav_cjk_font_ready = true;
    }
    return &nav_cjk_font;
}

// Montserrat has no CJK glyphs; fall back to the CJK composite font above so
// the remaining-time readout can show 时/分 while digits keep the large size.
static lv_font_t nav_time_font;
static bool nav_time_font_ready = false;
void ensure_nav_time_font() {
    if(nav_time_font_ready) return;
    nav_time_font = lv_font_montserrat_28;
    nav_time_font.fallback = ensure_nav_cjk_font();
    nav_time_font_ready = true;
}

// Touch-selected map style. -1 means "follow the phone snapshot"; a value in
// [0, 3] is a local override cycled by double-tapping the top of the map.
int nav_style_override = -1;
int nav_style_effective = 0;
int boot_logo_style = MOTO_BOOT_LOGO_BRAND;
lv_image_dsc_t boot_image_descriptor{};
bool boot_image_descriptor_ready = false;
// When the phone reconnects right after power-on, the full-screen connection
// success animation fires right behind the boot logo and reads as the logo
// lighting up twice. Suppress it inside this window after UI creation; later
// reconnects during use still play it.
std::int64_t ui_created_us = -1;
constexpr std::int64_t kBootSuccessSuppressUs = 8'000'000;

struct NavigationPalette {
    lv_color_t background;
    lv_color_t map_background;
    lv_color_t land;
    lv_color_t road;
    lv_color_t route;
    lv_color_t route_shadow;
    lv_color_t ink;
    lv_color_t ink_dim;
    lv_color_t panel;
};

// Panel colour compensation: the AMOLED panel renders noticeably more
// saturated than the design mockups, so every navigation palette colour is
// pulled slightly towards its own luma before use. 1.0 = no compensation.
// Note: no brightness scaling — darkening the palette crushed the dark
// themes' backgrounds and road network into invisibility.
constexpr float kPanelSaturationComp = 0.85F;

lv_color_t compensate_panel_color(lv_color_t c) {
    const float luma =
        0.299F * c.red + 0.587F * c.green + 0.114F * c.blue;
    const auto channel = [luma](std::uint8_t value) {
        const float out = luma + (static_cast<float>(value) - luma) *
                                      kPanelSaturationComp;
        return static_cast<std::uint8_t>(std::clamp(out + 0.5F, 0.0F, 255.0F));
    };
    return lv_color_make(channel(c.red), channel(c.green), channel(c.blue));
}

NavigationPalette navigation_palette(moto_nav_style_t style, bool night) {    (void)night;
    const int value = std::clamp(static_cast<int>(style), 0, 15);
    const int theme = value >> 2;
    const int layout = value & 3;
    NavigationPalette palette{};
    switch(theme) {
        case 1:  // 晨雾
            palette.background = LV_COLOR_MAKE(0xE9, 0xEE, 0xF5);
            palette.map_background = palette.background;
            palette.land = LV_COLOR_MAKE(0xD3, 0xDD, 0xE8);
            palette.road = LV_COLOR_MAKE(0xDD, 0xE5, 0xEE);
            palette.route = LV_COLOR_MAKE(0x0E, 0x9E, 0x6C);
            palette.route_shadow = lv_color_white();
            palette.ink = LV_COLOR_MAKE(0x17, 0x21, 0x2C);
            palette.ink_dim = LV_COLOR_MAKE(0x7A, 0x86, 0x94);
            palette.panel = lv_color_white();
            break;
        case 3:  // 霓虹街区
            palette.background = LV_COLOR_MAKE(0x06, 0x01, 0x09);
            palette.map_background = palette.background;
            palette.land = LV_COLOR_MAKE(0x2E, 0x1B, 0x42);
            palette.road = LV_COLOR_MAKE(0x24, 0x14, 0x36);
            palette.route = LV_COLOR_MAKE(0xFF, 0x3D, 0x9A);
            palette.route_shadow = lv_color_make(0x4A, 0x12, 0x33);
            palette.ink = LV_COLOR_MAKE(0xF7, 0xFA, 0xFC);
            palette.ink_dim = LV_COLOR_MAKE(0xA7, 0x9B, 0xB8);
            palette.panel = palette.route;
            break;
        case 0:  // 夜航
        case 2:  // 玄夜
        default:
            palette.background = theme == 2 ? lv_color_black()
                                            : lv_color_make(0x05, 0x08, 0x0C);
            palette.map_background = palette.background;
            palette.land = LV_COLOR_MAKE(0x1C, 0x29, 0x36);
            palette.road = LV_COLOR_MAKE(0x15, 0x1F, 0x2A);
            palette.route = lv_color_make(0x2F, 0xE3, 0xA0);
            palette.route_shadow = LV_COLOR_MAKE(0x14, 0x3D, 0x30);
            palette.ink = LV_COLOR_MAKE(0xF7, 0xFA, 0xFC);
            palette.ink_dim = LV_COLOR_MAKE(0x77, 0x82, 0x8F);
            palette.panel = lv_color_white();
            break;
    }
    switch(layout) {
        case 1:
            if(theme == 0) palette.background = LV_COLOR_MAKE(0x04, 0x07, 0x0A);
            if(theme == 1) palette.background = LV_COLOR_MAKE(0xE6, 0xEC, 0xF4);
            if(theme == 3) palette.background = LV_COLOR_MAKE(0x05, 0x01, 0x08);
            if(theme != 3) {
                palette.road = theme == 1 ? lv_color_make(0xDC, 0xE4, 0xEE)
                                          : lv_color_make(0x17, 0x22, 0x30);
            }
            if(theme != 1) palette.route_shadow = theme == 3
                ? lv_color_make(0x4A, 0x12, 0x33) : lv_color_make(0x15, 0x42, 0x34);
            break;
        case 2:
            if(theme == 0) palette.background = LV_COLOR_MAKE(0x03, 0x06, 0x0A);
            if(theme == 1) palette.background = LV_COLOR_MAKE(0xDF, 0xE7, 0xF0);
            if(theme == 3) palette.background = LV_COLOR_MAKE(0x04, 0x01, 0x07);
            if(theme != 3) {
                palette.road = theme == 1 ? lv_color_make(0xDB, 0xE4, 0xEE)
                                          : lv_color_make(0x15, 0x21, 0x2E);
            }
            if(theme != 1 && theme != 3) palette.route_shadow = LV_COLOR_MAKE(0x17, 0x3A, 0x2F);
            break;
        case 3:
            if(theme == 0) palette.background = LV_COLOR_MAKE(0x05, 0x08, 0x0B);
            if(theme == 1) palette.background = LV_COLOR_MAKE(0xE8, 0xEE, 0xF5);
            if(theme == 3) palette.background = LV_COLOR_MAKE(0x05, 0x01, 0x08);
            if(theme != 3) {
                palette.road = theme == 1 ? lv_color_make(0xD9, 0xE2, 0xEC)
                                          : lv_color_make(0x18, 0x24, 0x31);
            }
            if(theme != 1 && theme != 3) palette.route_shadow = LV_COLOR_MAKE(0x17, 0x3A, 0x2F);
            palette.map_background = theme == 1 ? lv_color_make(0xFB, 0xFD, 0xFF)
                : theme == 3 ? lv_color_make(0x12, 0x08, 0x21)
                : theme == 2 ? palette.background : lv_color_make(0x0C, 0x14, 0x1C);
            break;
        default:
            break;
    }
    palette.map_background = layout == 3 ? palette.map_background : palette.background;
    palette.background = compensate_panel_color(palette.background);
    palette.map_background = compensate_panel_color(palette.map_background);
    palette.land = compensate_panel_color(palette.land);
    palette.road = compensate_panel_color(palette.road);
    palette.route = compensate_panel_color(palette.route);
    palette.route_shadow = compensate_panel_color(palette.route_shadow);
    palette.ink = compensate_panel_color(palette.ink);
    palette.ink_dim = compensate_panel_color(palette.ink_dim);
    palette.panel = compensate_panel_color(palette.panel);
    return palette;
}

NavigationPalette nav_palette = navigation_palette(MOTO_NAV_STYLE_NIGHT_MINIMAL, false);
int nav_route_width = 9;
int nav_route_shadow_width = 22;
// Text that sits directly on the map must flip between ink and white with the
// land brightness. The palette's `ink` is tuned for HUD chips, not for the map.
lv_color_t readable_on_map(lv_color_t background) {
    const int luma = (static_cast<int>(background.red) * 299 +
                      static_cast<int>(background.green) * 587 +
                      static_cast<int>(background.blue) * 114) / 1000;
    // LV_COLOR_MAKE expands to a brace initialiser, so it cannot appear inside
    // a conditional expression.
    if(luma >= 140) return LV_COLOR_MAKE(0x1B, 0x26, 0x24);
    return LV_COLOR_MAKE(0xF4, 0xF7, 0xF6);
}

constexpr double kPi = 3.14159265358979323846;
constexpr int kCompassTickCount = 24;
constexpr int kSpeedTickCount = 18;
constexpr int kDesignWidth = 360;
constexpr std::uint32_t kPageDotsVisibleMs = 5'000;
constexpr std::uint32_t kCameraStatusLifetimeMs = 7'000;
// Keep LVGL, the UI interpolation timer and IMU presentation on the same
// cadence. 33 ms gives the renderer enough headroom per frame to hold 30 fps;
// the previous 25 ms deadline was missed on almost every frame.
constexpr std::uint32_t kRouteMotionFrameMs = 25;
static_assert(LV_DEF_REFR_PERIOD == kRouteMotionFrameMs,
              "LVGL refresh and map motion must use the same cadence");
constexpr std::uint32_t kConnectionSuccessHoldMs = 920;
constexpr std::uint8_t kDefaultPageOrder = MOTO_UI_PAGE_SPEED |
    (MOTO_UI_PAGE_COMPASS << 2U) | (MOTO_UI_PAGE_MUSIC << 4U);

enum class LifecycleVisual : std::uint8_t {
    Hidden = 0,
    PhoneOffline,
    PhoneConnecting,
    Connected,
    Ready,
    Planning,
};

constexpr int px(int value) {
    return value >= 0
               ? (value * MOTO_UI_CANVAS_WIDTH + kDesignWidth / 2) /
                     kDesignWidth
               : -((-value * MOTO_UI_CANVAS_WIDTH + kDesignWidth / 2) /
                   kDesignWidth);
}

constexpr double px(double value) {
    return value * static_cast<double>(MOTO_UI_CANVAS_WIDTH) /
           static_cast<double>(kDesignWidth);
}

// The USB reference art is authored directly on the physical 466 x 466 canvas.
// Keep this coordinate system independent from px(), whose 360-unit legacy is
// still used by the speed, compass, music and camera pages.
constexpr int nd(int value) { return value; }
constexpr lv_value_precise_t np(double value) {
    return static_cast<lv_value_precise_t>(value);
}

struct NavLayoutSpec {
    int compass_x, compass_y;
    int lane_base_y, lane_gap, lane_height;
    int signal_x, signal_y, signal_w, signal_h;
    int limit_x, limit_y, limit_radius, limit_border, limit_scale;
    const lv_font_t *limit_font;
    int speed_x, speed_y, speed_scale, unit_y, unit_scale;
    int remaining_x, remaining_y, remaining_scale, caption_y;
    int distance_x, distance_y, distance_w;
    const lv_font_t *distance_font;
    lv_text_align_t distance_align;
    int street_x, street_y, street_scale;
    int arrow_tip_x, arrow_tip_y, arrow_wing_x, arrow_wing_y, arrow_shaft_y;
};

NavLayoutSpec navigation_layout() {
    switch(nav_style_effective & 3) {
        case 1:
            return {372,150, 304,30,14, 64,180,120,44,
                    326,352,23,6,256,&lv_font_montserrat_20,
                    140,350,256,377,256, 233,359,272,335,
                    200,62,116,&lv_font_montserrat_24,LV_TEXT_ALIGN_LEFT,
                    200,91,176, 170,68,16,16,100};
        case 2:
            return {98,94, 128,30,20, 52,292,118,40,
                    94,244,33,8,265,&lv_font_montserrat_28,
                    233,315,416,369,224, 353,175,240,157,
                    264,68,120,&lv_font_montserrat_20,LV_TEXT_ALIGN_LEFT,
                    348,246,192, 233,66,18,18,96};
        case 3:
            return {74,84, 102,52,30, 340,168,110,40,
                    121,364,21,5,230,&lv_font_montserrat_20,
                    233,359,224,386,160, 345,365,304,331,
                    26,254,100,&lv_font_montserrat_18,LV_TEXT_ALIGN_CENTER,
                    0,0,256, 76,218,16,16,250};
        case 0:
        default:
            return {372,146, 120,57,34, 148,196,118,40,
                    96,236,34,8,274,&lv_font_montserrat_28,
                    233,323,448,382,240, 246,161,208,0,
                    144,240,120,&lv_font_montserrat_20,LV_TEXT_ALIGN_RIGHT,
                    358,284,192, 290,190,18,18,242};
    }
}

struct MapPolyline {
    const lv_point_precise_t *points = nullptr;
    std::uint16_t count = 0;
    const std::uint8_t *triangles = nullptr;
    std::uint16_t triangle_index_count = 0;
};

enum class MapGesture { Pending, Pan, Hold, Zoom, Rotate };

struct Ui {
    lv_obj_t *screen = nullptr;
    lv_obj_t *pages[MOTO_UI_PAGE_COUNT]{};
    lv_obj_t *page_dots[MOTO_UI_PAGE_COUNT]{};
    lv_timer_t *page_dots_timer = nullptr;
    moto_ui_page_t page = MOTO_UI_PAGE_NAVIGATION;
    bool page_dots_visible = true;
    std::uint16_t page_order = kDefaultPageOrder;
    bool explicit_page_order = false;

    lv_obj_t *battery = nullptr;
    lv_obj_t *charge_value = nullptr;
    lv_obj_t *charge_status = nullptr;
    lv_obj_t *charge_icon = nullptr;
    lv_point_t touch_start{}, touch_last{};
    lv_point_t page_swipe_start{};
    bool page_swipe_active = false;
    bool page_swiped = false;
    bool map_owns_touch = false;
    MapGesture map_gesture = MapGesture::Pending;
    std::uint32_t touch_started_ms = 0;
    std::uint32_t map_activity_ms = 0;
    std::uint32_t last_tap_ms = 0;
    lv_point_t last_tap{};
    bool tap_pending = false;
    bool touch_left_tap_zone = false;
    bool pinching = false;
    float pinch_last_scale = 1;
    moto_ui_map_projection_t map_projection{};
    float map_follow_scale = 1;
    // Double-tap toggles the close follow view and a route overview.
    bool map_overview = false;
    // Animated multiplier so the switch is a smooth zoom, not a jump.
    float map_overview_scale = 1;
    int map_ahead_y = 0;
    moto::ui::FollowView follow_target{};
    bool moving_fix = false;
    moto_map_focus_callback_t focus_callback = nullptr;
    void* focus_context = nullptr;
    bool phone_browsing = false;
    std::int32_t last_focus_latitude = 0, last_focus_longitude = 0;
    std::uint32_t focus_attempt_at = 0;
    int map_pan_x = 0, map_pan_y = 0;
    int map_angle = 0;  // Tenths of a degree, like LVGL transforms.
    float map_zoom_step = 0;
    float map_cos = 1, map_sin = 0;  // Scaled rotation.
    lv_obj_t *nav_map = nullptr;
    lv_obj_t *nav_map_surface = nullptr;
    lv_obj_t *nav_buildings[MOTO_UI_BUILDING_FOOTPRINT_CAPACITY]{};
    MapPolyline nav_building_lines[MOTO_UI_BUILDING_FOOTPRINT_CAPACITY]{};
    std::uint8_t nav_building_triangles[MOTO_UI_BUILDING_POINT_CAPACITY * 3]{};
    lv_point_precise_t nav_building_points[
        MOTO_UI_BUILDING_POINT_CAPACITY +
        MOTO_UI_BUILDING_FOOTPRINT_CAPACITY]{};
    float nav_building_x[MOTO_UI_BUILDING_POINT_CAPACITY]{};
    float nav_building_y[MOTO_UI_BUILDING_POINT_CAPACITY]{};
    float nav_building_target_x[MOTO_UI_BUILDING_POINT_CAPACITY]{};
    float nav_building_target_y[MOTO_UI_BUILDING_POINT_CAPACITY]{};
    moto_ui_building_span_t
        nav_building_spans[MOTO_UI_BUILDING_FOOTPRINT_CAPACITY]{};
    std::uint8_t nav_building_point_count = 0;
    std::uint8_t nav_building_footprint_count = 0;
    std::uint32_t nav_building_scene_revision = 0;
    lv_obj_t *nav_roads[MOTO_UI_ROAD_POLYLINE_CAPACITY]{};
    MapPolyline nav_road_lines[MOTO_UI_ROAD_POLYLINE_CAPACITY]{};
    lv_point_precise_t nav_road_points[MOTO_UI_ROAD_POINT_CAPACITY]{};
    float nav_road_x[MOTO_UI_ROAD_POINT_CAPACITY]{};
    float nav_road_y[MOTO_UI_ROAD_POINT_CAPACITY]{};
    float nav_road_target_x[MOTO_UI_ROAD_POINT_CAPACITY]{};
    float nav_road_target_y[MOTO_UI_ROAD_POINT_CAPACITY]{};
    moto_ui_polyline_span_t
        nav_road_spans[MOTO_UI_ROAD_POLYLINE_CAPACITY]{};
    std::uint8_t nav_road_point_count = 0;
    std::uint8_t nav_road_polyline_count = 0;
    std::uint32_t nav_road_scene_revision = 0;
    lv_obj_t *nav_road_name_labels[3]{};
    std::uint8_t nav_road_label_span[3]{};
    // Anchor on the closest point of a road segment, not only a vertex, so
    // long straight roads with sparse points still get a nearby label.
    float nav_road_label_x[3]{};
    float nav_road_label_y[3]{};
    std::uint8_t nav_road_label_count = 0;
    lv_obj_t *nav_route_shadow = nullptr;
    lv_obj_t *nav_route = nullptr;
    MapPolyline nav_route_shadow_line{};
    MapPolyline nav_route_line{};    lv_point_precise_t nav_route_points[MOTO_UI_ROUTE_POINT_CAPACITY]{};
    float nav_route_x[MOTO_UI_ROUTE_POINT_CAPACITY]{};
    float nav_route_y[MOTO_UI_ROUTE_POINT_CAPACITY]{};
    float nav_route_target_x[MOTO_UI_ROUTE_POINT_CAPACITY]{};
    float nav_route_target_y[MOTO_UI_ROUTE_POINT_CAPACITY]{};
    std::uint8_t nav_route_point_count = 0;
    std::uint8_t nav_route_target_count = 0;
    std::uint32_t nav_route_identity = 0;
    std::uint32_t nav_route_generation = 0;
    lv_timer_t *nav_route_motion_timer = nullptr;
    lv_obj_t *nav_marker = nullptr;
    lv_obj_t *nav_pixel_grid = nullptr;
    lv_obj_t *nav_chrome = nullptr;
    lv_obj_t *nav_status = nullptr;
    lv_obj_t *nav_distance = nullptr;
    lv_obj_t *nav_distance_shadow = nullptr;
    lv_obj_t *nav_unit = nullptr;
    lv_obj_t *nav_unit_shadow = nullptr;
    lv_obj_t *nav_maneuver = nullptr;
    moto_maneuver_t nav_maneuver_type = MOTO_MANEUVER_STRAIGHT;
    lv_obj_t *nav_limit = nullptr;
    lv_obj_t *nav_limit_value = nullptr;
    lv_obj_t *nav_speed_gauge = nullptr;
    lv_obj_t *nav_speed = nullptr;
    lv_obj_t *nav_speed_unit = nullptr;
    lv_obj_t *nav_street = nullptr;
    lv_obj_t *nav_remaining_panel = nullptr;
    lv_obj_t *nav_remaining = nullptr;
    lv_obj_t *nav_remaining_caption = nullptr;
    lv_obj_t *nav_compass_label = nullptr;
    lv_obj_t *nav_limit_caption = nullptr;
    lv_obj_t *nav_speed_caption = nullptr;
    lv_obj_t *nav_progress = nullptr;
    std::uint8_t nav_progress_percent = 0;
    lv_color_t nav_progress_color = kIce;

    // Upcoming-junction strip: one lamp plus up to five lane arrows. It is a
    // single drawing surface so a lane count change costs one invalidation
    // instead of creating and destroying LVGL objects at 40 Hz.
    lv_obj_t *nav_lane_panel = nullptr;
    lv_obj_t *nav_signal_ring = nullptr;
    lv_obj_t *nav_signal_value = nullptr;
    // Slim two-tone compass needle mirrored to the left of the traffic light.
    // It turns with the fused heading so north stays correct on the map.
    lv_obj_t *nav_compass_ring = nullptr;
    float nav_compass_heading_rad = 0;
    // The fused heading repeats for many consecutive ticks; invalidating the
    // compass ring for an unchanged angle repaints it at the frame rate.
    int nav_compass_heading_deg = -1;
    uint8_t nav_lane_count = 0;
    uint8_t nav_lane_recommended_mask = 0;
    uint8_t nav_lane_turns[MOTO_UI_LANE_CAPACITY]{};
    moto_signal_t nav_signal = MOTO_UI_SIGNAL_UNKNOWN;

    // A full-screen empty-state surface replaces the old tiny
    // WAITING FOR PHONE / WAITING FOR ROUTE caption. It is kept inside the
    // navigation page so the speed and compass tools remain independently
    // usable while the phone is disconnected.
    lv_obj_t *nav_lifecycle = nullptr;
    lv_obj_t *nav_lifecycle_symbol = nullptr;
    lv_obj_t *nav_lifecycle_title = nullptr;
    lv_obj_t *nav_lifecycle_subtitle = nullptr;
    lv_timer_t *nav_lifecycle_timer = nullptr;
    lv_timer_t *nav_success_timer = nullptr;
    moto_ui_phone_connection_t phone_connection = MOTO_UI_PHONE_OFFLINE;
    LifecycleVisual lifecycle_visual = LifecycleVisual::Hidden;
    LifecycleVisual lifecycle_target = LifecycleVisual::Hidden;
    std::uint16_t lifecycle_phase_deg = 0;
    bool lifecycle_success_active = false;
    bool navigation_has_guidance = false;
    bool navigation_route_request_in_flight = false;

    lv_obj_t *speed_arc = nullptr;
    lv_obj_t *speed_value = nullptr;
    lv_obj_t *speed_ticks[kSpeedTickCount]{};
    lv_point_precise_t speed_tick_points[kSpeedTickCount][2]{};

    lv_obj_t *compass_heading = nullptr;
    lv_obj_t *compass_cardinal = nullptr;
    lv_obj_t *compass_speed = nullptr;
    lv_obj_t *compass_ticks[kCompassTickCount]{};
    lv_point_precise_t compass_tick_points[kCompassTickCount][2]{};
    lv_obj_t *compass_letters[4]{};

    lv_obj_t *recording_dot = nullptr;
    lv_obj_t *music_artwork = nullptr;
    lv_image_dsc_t artwork_desc{};
    alignas(4) std::uint8_t artwork_pixels[MOTO_ARTWORK_SIDE * MOTO_ARTWORK_SIDE * 2]{};
    lv_obj_t *music_source = nullptr;
    lv_obj_t *music_title = nullptr;
    lv_obj_t *music_artist = nullptr;
    lv_obj_t *music_buttons[4]{};
    lv_obj_t *music_button_labels[4]{};
    moto_music_state_t music{};
    char music_source_text[32]{};
    char music_title_text[64]{};
    char music_artist_text[48]{};

    lv_obj_t *camera_name = nullptr;
    lv_obj_t *camera_status = nullptr;
    lv_obj_t *camera_time = nullptr;
    lv_obj_t *camera_battery = nullptr;
    lv_obj_t *camera_buttons[2]{};
    lv_timer_t *camera_timer = nullptr;
    char camera_name_text[32]{};
    moto_camera_state_t camera{};
    std::uint32_t camera_received_ms = 0;
    bool camera_page_enabled = false;
    moto_camera_command_callback_t camera_callback = nullptr;
    void *camera_callback_context = nullptr;

    moto_music_command_callback_t music_callback = nullptr;
    void *music_callback_context = nullptr;
    moto_page_change_callback_t page_callback = nullptr;
    void *page_callback_context = nullptr;
    moto_demo_change_callback_t demo_callback = nullptr;
    void *demo_callback_context = nullptr;
    bool music_page_enabled = true;
    bool demo_active = false;
    bool reduce_motion = false;
} ui;

void reset_ui_state() {
    static_assert(std::is_trivially_copyable_v<Ui>,
                  "Ui must remain safe to reset without a stack temporary");

    // `ui = {}` materializes the complete aggregate as a temporary.  The
    // offline map buffers make Ui about 15 KiB, so that temporary can consume
    // nearly the whole ESP-IDF main-task stack before LVGL is called.  Clear
    // the retained instance in place and restore the two non-zero defaults.
    std::memset(&ui, 0, sizeof(ui));
    ui.page = MOTO_UI_PAGE_NAVIGATION;
    ui.page_dots_visible = true;
    ui.page_order = kDefaultPageOrder;
    ui.map_cos = 1;
    ui.map_follow_scale = 1;
    ui.follow_target.scale = 1;
    ui.nav_maneuver_type = MOTO_MANEUVER_STRAIGHT;
    ui.phone_connection = MOTO_UI_PHONE_OFFLINE;
    ui.lifecycle_visual = LifecycleVisual::Hidden;
    ui.lifecycle_target = LifecycleVisual::Hidden;
    ui.music_page_enabled = true;
    // Force the first geometry payload to bind every mutable LVGL line even
    // when its protocol revision happens to start at zero.
    ui.nav_route_generation = ~std::uint32_t{0};
    ui.nav_route_identity = ~std::uint32_t{0};
    ui.nav_road_scene_revision = ~std::uint32_t{0};
    ui.nav_building_scene_revision = ~std::uint32_t{0};
}

lv_obj_t *make_layer(lv_obj_t *parent) {
    lv_obj_t *layer = lv_obj_create(parent);
    lv_obj_remove_style_all(layer);
    lv_obj_set_size(layer, MOTO_UI_CANVAS_WIDTH, MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_pos(layer, 0, 0);
    lv_obj_remove_flag(layer, LV_OBJ_FLAG_SCROLLABLE);
    return layer;
}

lv_obj_t *make_label(lv_obj_t *parent, const lv_font_t *font,
                     lv_color_t color, const char *text) {
    lv_obj_t *label = lv_label_create(parent);
    lv_obj_set_style_text_font(label, font, 0);
    lv_obj_set_style_text_color(label, color, 0);
    lv_label_set_text(label, text);
    return label;
}

void copy_text(char *destination, std::size_t capacity, const char *source,
               const char *fallback) {
    if(capacity == 0) return;
    const char *value = source != nullptr && source[0] != '\0' ? source : fallback;
    std::snprintf(destination, capacity, "%s", value != nullptr ? value : "");
}

lv_color_t traffic_color(moto_traffic_t traffic) {
    switch(traffic) {
        case MOTO_TRAFFIC_SLOW: return kAmber;
        case MOTO_TRAFFIC_CONGESTED:
        case MOTO_TRAFFIC_SEVERE: return kRed;
        // The phone mirror keeps the style's route colour when traffic is
        // clear or unknown.
        default: return nav_ink_accent;
    }
}

const char *cardinal_name(std::uint16_t heading) {
    static const char *names[] = {"N", "NE", "E", "SE", "S", "SW", "W", "NW"};
    return names[((heading + 22U) / 45U) % 8U];
}

void draw_vehicle_marker(lv_event_t *event) {
    lv_obj_t *object = lv_event_get_target_obj(event);
    lv_area_t area;
    lv_obj_get_coords(object, &area);
    lv_layer_t *layer = lv_event_get_layer(event);
    const int cx = area.x1 + lv_area_get_width(&area) / 2;
    const int cy = area.y1 + lv_area_get_height(&area) / 2;
    const int layout = nav_style_effective & 3;
    // Heading arrow with the apex pointing toward the direction of travel. The
    // marker object is rotated by ui.map_angle (the map is heading-up), so an
    // arrow drawn pointing "up" in local space always leads the rider.
    const int half = layout == 3 ? px(8) : layout == 0 ? px(10) : px(11);
    const int tip = half + px(4);   // apex above the centre
    const int tail = px(5);         // base sits slightly below the centre

    auto tri = [&](int h, int t, int tl, lv_color_t color) {
        lv_draw_triangle_dsc_t dsc;
        lv_draw_triangle_dsc_init(&dsc);
        dsc.color = color;
        dsc.opa = LV_OPA_COVER;
        dsc.p[0] = {static_cast<lv_value_precise_t>(cx),
                    static_cast<lv_value_precise_t>(cy - t)};
        dsc.p[1] = {static_cast<lv_value_precise_t>(cx - h),
                    static_cast<lv_value_precise_t>(cy + tl)};
        dsc.p[2] = {static_cast<lv_value_precise_t>(cx + h),
                    static_cast<lv_value_precise_t>(cy + tl)};
        lv_draw_triangle(layer, &dsc);
    };
    // A dark rim keeps the route-coloured arrow legible over light roads.
    tri(half + px(2), tip + px(2), tail + px(2), nav_palette.map_background);
    tri(half, tip, tail, nav_palette.route);
}

/// Two sharp blades meeting at the centre, matching the reference compass:
/// red points north, dark slate points south, with a small light pin.
void draw_nav_compass_needle(lv_event_t *event) {
    PROF_T0();
    lv_layer_t *layer = lv_event_get_layer(event);
    lv_obj_t *object = lv_event_get_target_obj(event);
    lv_area_t area;
    lv_obj_get_coords(object, &area);
    const float cx = area.x1 + lv_area_get_width(&area) * 0.5F;
    const float cy = area.y1 + lv_area_get_height(&area) * 0.5F;
    const float heading = ui.nav_compass_heading_rad;
    const float ux = std::sin(-heading);
    const float uy = -std::cos(-heading);
    const float vx = -uy, vy = ux;

    // Widest at the joint, tapering to a sharp tip.
    auto blade = [&](float sign, float length, float half_width,
                     lv_color_t color, lv_opa_t opa) {
        const float dx = ux * sign, dy = uy * sign;
        lv_draw_triangle_dsc_t triangle;
        lv_draw_triangle_dsc_init(&triangle);
        triangle.color = color;
        triangle.opa = opa;
        triangle.p[0] = {static_cast<lv_value_precise_t>(cx + dx * length),
                         static_cast<lv_value_precise_t>(cy + dy * length)};
        triangle.p[1] = {static_cast<lv_value_precise_t>(cx + vx * half_width),
                         static_cast<lv_value_precise_t>(cy + vy * half_width)};
        triangle.p[2] = {static_cast<lv_value_precise_t>(cx - vx * half_width),
                         static_cast<lv_value_precise_t>(cy - vy * half_width)};
        lv_draw_triangle(layer, &triangle);
    };
    // A slightly larger white pass leaves a clean rim around the needle.
    blade(1.0F, px(21.1), px(5.3), kWhite, LV_OPA_70);
    blade(-1.0F, px(22.1), px(5.3), kWhite, LV_OPA_70);
    blade(1.0F, px(23.8), px(4.8), LV_COLOR_MAKE(0xE2, 0x23, 0x1F),
          LV_OPA_COVER);
    blade(-1.0F, px(21.1), px(4.8), LV_COLOR_MAKE(0x6E, 0x74, 0x7C),
          LV_OPA_COVER);
    PROF_ADD(5);
}

int visible_pages(moto_ui_page_t (&pages)[MOTO_UI_PAGE_COUNT]) {
    pages[0] = MOTO_UI_PAGE_NAVIGATION;
    int count = 1;
    unsigned seen = 0U;
    const unsigned bits = ui.explicit_page_order ? 3U : 2U;
    for(unsigned i = 0; i < (ui.explicit_page_order ? 4U : 3U); ++i) {
        const auto page = static_cast<moto_ui_page_t>((ui.page_order >> (bits * i)) & ((1U << bits) - 1U));
        if(page == MOTO_UI_PAGE_NAVIGATION) break;
        if(page >= MOTO_UI_PAGE_COUNT || (seen & (1U << page)) != 0U ||
           (!ui.explicit_page_order && page == MOTO_UI_PAGE_MUSIC && !ui.music_page_enabled)) continue;
        seen |= 1U << page;
        pages[count++] = page;
    }
    if(!ui.explicit_page_order && ui.camera_page_enabled) pages[count++] = MOTO_UI_PAGE_CAMERA;
    return count;
}

bool page_visible(moto_ui_page_t page) {
    moto_ui_page_t pages[MOTO_UI_PAGE_COUNT];
    const int count = visible_pages(pages);
    return std::find(pages, pages + count, page) != pages + count;
}

void update_page_dots() {
    moto_ui_page_t pages[MOTO_UI_PAGE_COUNT];
    const int count = visible_pages(pages);
    for(int i = 0; i < MOTO_UI_PAGE_COUNT; ++i) {
        const bool active = i < count && pages[i] == ui.page;
        lv_obj_set_size(ui.page_dots[i], px(active ? 16 : 5), px(5));
        lv_obj_set_style_radius(ui.page_dots[i], px(3), 0);
        lv_obj_set_style_bg_color(ui.page_dots[i], active ? kWhite : kGraphite, 0);
        lv_obj_set_x(ui.page_dots[i], px(178 + (i * 2 - count + 1) * 11 - (active ? 5 : 0)));
        if(false) {  // page tabs removed per product request
            lv_obj_remove_flag(ui.page_dots[i], LV_OBJ_FLAG_HIDDEN);
        } else {
            lv_obj_add_flag(ui.page_dots[i], LV_OBJ_FLAG_HIDDEN);
        }
    }
}

void hide_page_dots(lv_timer_t *) {
    ui.page_dots_visible = false;
    update_page_dots();
    if(ui.page_dots_timer != nullptr) lv_timer_pause(ui.page_dots_timer);
}

void reveal_page_dots() {
    if(ui.screen == nullptr || ui.page_dots[0] == nullptr) return;
    ui.page_dots_visible = true;
    update_page_dots();
    if(ui.page_dots_timer != nullptr) {
        lv_timer_set_period(ui.page_dots_timer, kPageDotsVisibleMs);
        lv_timer_reset(ui.page_dots_timer);
        lv_timer_resume(ui.page_dots_timer);
    }
}

void show_page(moto_ui_page_t page, bool reveal_on_same_page = false) {
    if(page < MOTO_UI_PAGE_NAVIGATION || page >= MOTO_UI_PAGE_COUNT) return;
    if(!page_visible(page)) page = MOTO_UI_PAGE_NAVIGATION;
    const bool changed = page != ui.page;
    ui.page = page;
    if(changed) {
        ui.map_owns_touch = false;
        ui.tap_pending = false;
        if(ui.battery) {
            const bool battery_at_top = page == MOTO_UI_PAGE_MUSIC || page == MOTO_UI_PAGE_CAMERA;
            lv_obj_align(ui.battery, battery_at_top ? LV_ALIGN_TOP_MID : LV_ALIGN_BOTTOM_MID,
                         0, battery_at_top ? px(12) : px(-28));
        }
    }
    for(int i = 0; i < MOTO_UI_PAGE_COUNT; ++i) {
        if(i == static_cast<int>(page)) {
            lv_obj_remove_flag(ui.pages[i], LV_OBJ_FLAG_HIDDEN);
        } else {
            lv_obj_add_flag(ui.pages[i], LV_OBJ_FLAG_HIDDEN);
        }
    }
    // The navigation page owns the panel through the compositor; every other
    // page is rendered by LVGL.
    if(page == MOTO_UI_PAGE_NAVIGATION) compositor_start();
    else compositor_stop();
    update_page_dots();
    // Navigation state arrives continuously. Only a real page transition or
    // user action may restart the five-second affordance timer.
    if(changed || reveal_on_same_page) reveal_page_dots();
}

void step_page(bool next, lv_indev_t *indev) {
    moto_ui_page_t pages[MOTO_UI_PAGE_COUNT];
    const int count = visible_pages(pages);
    const int current = static_cast<int>(std::find(pages, pages + count, ui.page) - pages);
    const auto requested = pages[(current + (next ? 1 : count - 1)) % count];
    if(requested != ui.page) {
        show_page(requested, true);
        if(ui.page_callback) ui.page_callback(requested, ui.page_callback_context);
    }
    reveal_page_dots();
    if(lv_indev_get_state(indev) == LV_INDEV_STATE_PRESSED) lv_indev_wait_release(indev);
}

void page_touch_event(lv_event_t *event) {
    auto *target = lv_event_get_target_obj(event);
    if(target != lv_event_get_current_target_obj(event)) return;
    auto *indev = lv_indev_active();
    if(!indev) return;
    const auto code = lv_event_get_code(event);
    lv_point_t point;
    lv_indev_get_point(indev, &point);
    if(code == LV_EVENT_PRESSED) {
        reveal_page_dots();
        ui.page_swiped = false;
        const bool map_target = target == ui.nav_map;
        ui.page_swipe_active = !(ui.page == MOTO_UI_PAGE_NAVIGATION &&
                                ui.nav_route_point_count >= 2 && map_target);
        ui.page_swipe_start = point;
    } else if(ui.page_swipe_active) {
        const int dx = point.x - ui.page_swipe_start.x;
        const int dy = point.y - ui.page_swipe_start.y;
        // Real controllers can repeat the same coordinate between new samples.
        // Count total displacement rather than consecutive high-velocity samples.
        if(code != LV_EVENT_PRESS_LOST && std::abs(dx) >= px(50) &&
           std::abs(dx) * 10 >= std::abs(dy) * 14) {
            ui.page_swiped = true;
            ui.page_swipe_active = false;
            step_page(dx < 0, indev);
        } else if(code == LV_EVENT_RELEASED || code == LV_EVENT_PRESS_LOST) {
            ui.page_swipe_active = false;
        }
    }
}

void install_page_touch(lv_obj_t *object) {
    for(auto code : {LV_EVENT_PRESSED, LV_EVENT_PRESSING, LV_EVENT_RELEASED, LV_EVENT_PRESS_LOST})
        lv_obj_add_event_cb(object, page_touch_event, code, nullptr);
    const std::uint32_t count = lv_obj_get_child_count(object);
    for(std::uint32_t i = 0; i < count; ++i)
        install_page_touch(lv_obj_get_child(object, static_cast<int32_t>(i)));
}

void draw_map_line(lv_layer_t *layer, const lv_draw_line_dsc_t &line) {
    // Draw each segment as one anti-aliased stroke. Splitting long diagonals
    // into clipped bands used to leave visible seams and stepped edges, which
    // read as jaggies on the round display.
    lv_draw_line(layer, &line);
}

void draw_map_polyline(lv_event_t *event) {
    PROF_T0();
    lv_obj_t *object = lv_event_get_target_obj(event);
    const auto code = lv_event_get_code(event);
    if(code == LV_EVENT_REFR_EXT_DRAW_SIZE) {
        auto *size = static_cast<int32_t *>(lv_event_get_param(event));
        *size = std::max(*size, lv_obj_get_style_line_width(object, LV_PART_MAIN));
        return;
    }
    if(code != LV_EVENT_DRAW_MAIN) return;
    const auto *polyline = static_cast<const MapPolyline *>(
        lv_event_get_user_data(event));
    if(polyline->points == nullptr || polyline->count < 2) return;
    lv_layer_t *layer = lv_event_get_layer(event);
    lv_area_t object_area;
    lv_obj_get_coords(object, &object_area);
    lv_draw_line_dsc_t line;
    lv_draw_line_dsc_init(&line);
    line.base.layer = layer;
    lv_obj_init_draw_line_dsc(object, LV_PART_MAIN, &line);
    if(polyline->triangle_index_count != 0) {
        lv_draw_triangle_dsc_t fill;
        lv_draw_triangle_dsc_init(&fill);
        fill.color = lv_obj_get_style_bg_color(object, LV_PART_MAIN);
        // Footprints are a translucent land wash; honour the object's alpha.
        fill.opa = lv_obj_get_style_bg_opa(object, LV_PART_MAIN);
        for(std::uint16_t i = 0; i < polyline->triangle_index_count; i += 3) {
            for(int corner = 0; corner < 3; ++corner) {
                fill.p[corner] = polyline->points[polyline->triangles[i + corner]];
                fill.p[corner].x += object_area.x1;
                fill.p[corner].y += object_area.y1;
            }
            lv_draw_triangle(layer, &fill);
        }
    }
    for(std::uint16_t index = 1; index < polyline->count; ++index) {
        line.p1 = polyline->points[index - 1];
        line.p2 = polyline->points[index];
        line.p1.x += object_area.x1;
        line.p2.x += object_area.x1;
        line.p1.y += object_area.y1;
        line.p2.y += object_area.y1;
        draw_map_line(layer, line);
        line.round_start = 0;
    }
    PROF_ADD(0);
}

#if defined(ESP_PLATFORM)
// ---------------------------------------------------------------------------
// Map rasteriser.
//
// LVGL's anti-aliased skew-line rasteriser builds four per-row masks over the
// segment bounding box. On a rotating map almost every road segment is a
// diagonal, so the cost grew with the bbox area and dominated the frame
// (~170-215 ms of a ~350 ms frame). The map is only a 466x466 window of short
// segments, so a purpose-built capsule/triangle rasteriser into one persistent
// canvas is far cheaper: work is proportional to the painted pixels, not to
// the bounding boxes.
//
// The canvas is kept in the CO5300's wire byte order (RGB565_SWAPPED). The
// display itself renders in that format, so the LVGL image blit per strip is
// a straight memcpy with no swap or per-pixel conversion.
// ---------------------------------------------------------------------------
struct MapCanvas {
    lv_image_dsc_t dsc{};
    std::uint16_t *pixels = nullptr;
    std::uint32_t signature = 0;
    bool rendered = false;
};

MapCanvas map_canvas;

inline std::uint16_t canvas_swapped(std::uint16_t native) {
    return static_cast<std::uint16_t>((native >> 8) | (native << 8));
}

// GCC keeps libm calls for ceil/floor on xtensa even with -ffinite-math-only,
// and the capsule rasteriser asks four times per row. A truncating conversion
// plus a sign fix is a handful of cycles and stays exact over the canvas
// range, which is all this code ever sees.
inline int fast_floor(float value) {
    const int truncated = static_cast<int>(value);
    return truncated - (value < static_cast<float>(truncated) ? 1 : 0);
}

inline int fast_ceil(float value) {
    const int truncated = static_cast<int>(value);
    return truncated + (value > static_cast<float>(truncated) ? 1 : 0);
}

inline std::uint16_t canvas_pixel(lv_color_t color) {
    return canvas_swapped(lv_color_to_u16(color));
}

inline std::uint16_t canvas_mix(std::uint16_t dst_native,
                                std::uint16_t src_native, unsigned alpha) {
    // Multiply-and-shift instead of three divisions by 255: the anti-aliased
    // fringe of every road and footprint goes through here, and a division
    // costs an order of magnitude more than the rest of the pixel.
    // Red and blue MUST be blended separately: blending them through the
    // joint 0xF81F mask lets the red product's low bits (left-shifted by 11)
    // spill into the blue field after the >>8, tinting every mixed pixel
    // towards blue (or clipping it towards yellow when blue overflows).
    const unsigned inverse = 255U - alpha;
    const unsigned red =
        ((((src_native >> 11) & 0x1FU) * alpha +
          ((dst_native >> 11) & 0x1FU) * inverse) >> 8) & 0x1FU;
    const unsigned green =
        ((((src_native >> 5) & 0x3FU) * alpha +
          ((dst_native >> 5) & 0x3FU) * inverse) >> 8) & 0x3FU;
    const unsigned blue =
        (((src_native & 0x1FU) * alpha +
          (dst_native & 0x1FU) * inverse) >> 8) & 0x1FU;
    return static_cast<std::uint16_t>((red << 11) | (green << 5) | blue);
}

// The rasteriser writes into a window of a full-screen canvas. The navigation
// compositor renders the map band by band straight into internal SRAM, where a
// pixel costs a couple of nanoseconds instead of the ~250 ns a random 16-bit
// read-modify-write takes in PSRAM; the legacy LVGL map surface still renders
// the whole canvas at once.
struct CanvasTarget {
    std::uint16_t *pixels = nullptr;
    int origin_y = 0;
    int rows = MOTO_UI_CANVAS_HEIGHT;
};

CanvasTarget canvas_target;

inline int canvas_min_y() { return canvas_target.origin_y; }

inline int canvas_max_y() {
    return canvas_target.origin_y + canvas_target.rows - 1;
}

inline std::uint16_t *canvas_row(int y) {
    return canvas_target.pixels +
           static_cast<std::size_t>(y - canvas_target.origin_y) *
               MOTO_UI_CANVAS_WIDTH;
}

// The bezel rings are baked into a block-averaged alpha plane, so the background
// fill applies them with one lookup per 4x4 block instead of streaming a 147 KB
// ring mask through the geometry pass.
constexpr int kRingQShift = 2;
constexpr int kRingQCols =
    (MOTO_UI_CANVAS_WIDTH + (1 << kRingQShift) - 1) >> kRingQShift;
constexpr int kRingQRows =
    (MOTO_UI_CANVAS_HEIGHT + (1 << kRingQShift) - 1) >> kRingQShift;

// The bezel rings are four narrow annuli close to the rim, so they only ever
// cover the background: baking them into the same block plane lets the fill
// apply them for free and takes the 147 KB ring stream out of the geometry
// pass. Blocks are averaged, so a block straddling an annulus edge lands
// halfway between the inside and outside tint.
std::uint8_t ring_alpha_q[kRingQCols * kRingQRows];
bool ring_alpha_q_ready = false;

// Darkens a native-order pixel towards black; alpha 0 is the identity.
inline std::uint16_t canvas_darken(std::uint16_t native, unsigned alpha) {
    const unsigned inverse = 256U - alpha;
    // Red and blue blended separately — see canvas_mix for why the joint
    // 0xF81F mask spills red's low product bits into the blue field.
    const unsigned red =
        ((((native >> 11) & 0x1FU) * inverse) >> 8) & 0x1FU;
    const unsigned green =
        ((((native >> 5) & 0x3FU) * inverse) >> 8) & 0x3FU;
    const unsigned blue =
        (((native & 0x1FU) * inverse) >> 8) & 0x1FU;
    return static_cast<std::uint16_t>((red << 11) | (green << 5) | blue);
}

inline void canvas_put(int x, int y, std::uint16_t src, unsigned alpha) {
    if(x < 0 || y < canvas_min_y() || x >= MOTO_UI_CANVAS_WIDTH ||
       y > canvas_max_y()) {
        return;
    }
    if((nav_style_effective & 3) == 3) {
        const int dx = x - 233;
        const int dy = y - 226;
        if(dx * dx + dy * dy > 96 * 96) return;
    }
    std::uint16_t &pixel = canvas_row(y)[x];
    if(alpha >= 255U) {
        pixel = src;
    } else if(alpha != 0) {
        pixel = canvas_swapped(canvas_mix(
            canvas_swapped(pixel), canvas_swapped(src), alpha));
    }
}

inline void canvas_fill_span(int y, int first, int last, std::uint16_t src) {
    if((nav_style_effective & 3) == 3) {
        const int dy = y - 226;
        if(std::abs(dy) > 96) return;
        const int reach = static_cast<int>(std::sqrt(96 * 96 - dy * dy));
        first = std::max(first, 233 - reach);
        last = std::min(last, 233 + reach);
    }
    if(last < first) return;
    std::uint16_t *row = canvas_row(y);
    for(int x = first; x <= last; ++x) row[x] = src;
}

// Anti-aliased capsule: a thick segment with round caps. Each row is solved as
// an interval, so only the two boundary pixels need the square root and the
// interior is a straight span fill.
//
// `solid` paints a slightly inflated, fully opaque capsule instead. The
// incremental repaint erases the previous frame's geometry with it: the extra
// pixel guarantees the anti-aliased fringe of the earlier pass is overwritten.
// A round cap's half width only depends on dy/radius, so the square root is
// replaced by a 1/64 ramp lookup: the caps ask for it up to four times per
// row, and an inlined sqrt call costs ~100 cycles on this part.
float cap_arch[65];
bool cap_arch_ready = false;

void build_cap_arch() {
    for(int i = 0; i <= 64; ++i) {
        const float t = static_cast<float>(i) * (1.0F / 64.0F);
        cap_arch[i] = std::sqrt(1.0F - t * t);
    }
    cap_arch_ready = true;
}

inline float cap_half_width(float radius, float inverse_radius, float dy) {
    int step = static_cast<int>(std::fabs(dy) * inverse_radius * 64.0F + 0.5F);
    if(step < 0) step = 0;
    if(step > 64) step = 64;
    return radius * cap_arch[step];
}

void canvas_capsule(float x0, float y0, float x1, float y1, float radius,
                    std::uint16_t src, bool solid = false) {
    const float extent = solid ? radius + 1.0F : radius;
    const float outer = extent + 0.5F;
    const float dx = x1 - x0;
    const float dy = y1 - y0;
    const float length_squared = dx * dx + dy * dy;
    const int min_y = std::max(
        canvas_min_y(), fast_floor(std::fmin(y0, y1) - outer));
    const int max_y = std::min(
        canvas_max_y(), fast_ceil(std::fmax(y0, y1) + outer));
    if(max_y < min_y) return;
    const float length = std::sqrt(length_squared);

    const float top = std::fmin(y0, y1);
    const float bottom = std::fmax(y0, y1);
    const bool slanted = std::fabs(dy) > 1e-3F;
    const bool sheared = std::fabs(dx) > 1e-3F;
    const float slope = slanted ? dx / dy : 0.0F;
    const float outer_reach = slanted ? outer * length / std::fabs(dy) : 0.0F;
    const float inverse_dx = sheared ? 1.0F / dx : 0.0F;
    const float left_x = std::fmin(x0, x1);
    const float right_x = std::fmax(x0, x1);
    if(!cap_arch_ready) build_cap_arch();
    const float inverse_outer = 1.0F / outer;

    // One horizontal chord of the capsule at sub-row height py. Returning only
    // the outer interval is enough: coverage is accumulated per sub-row.
    const auto row_span = [&](float py, float &lo, float &hi) {
        float found_lo = 1e30F;
        float found_hi = -1e30F;

        // The part of the row whose foot on the segment line lies on the
        // segment itself.
        float t_lo = -1e30F;
        float t_hi = 1e30F;
        bool window = true;
        if(sheared) {
            const float t0 = x0 - (py - y0) * dy * inverse_dx;
            const float t1 = x0 + (length_squared - (py - y0) * dy) * inverse_dx;
            t_lo = std::fmin(t0, t1);
            t_hi = std::fmax(t0, t1);
        } else if(py < top || py > bottom) {
            window = false;
        }

        if(window) {
            if(slanted) {
                const float centre = x0 + (py - y0) * slope;
                const float a = std::fmax(centre - outer_reach, t_lo);
                const float b = std::fmin(centre + outer_reach, t_hi);
                if(a <= b) {
                    found_lo = std::fmin(found_lo, a);
                    found_hi = std::fmax(found_hi, b);
                }
            } else if(std::fabs(py - y0) <= outer) {
                const float a = std::fmax(left_x, t_lo);
                const float b = std::fmin(right_x, t_hi);
                if(a <= b) {
                    found_lo = std::fmin(found_lo, a);
                    found_hi = std::fmax(found_hi, b);
                }
            }
        }

        const float dy0 = py - y0;
        if(std::fabs(dy0) <= outer) {
            const float half = cap_half_width(outer, inverse_outer, dy0);
            found_lo = std::fmin(found_lo, x0 - half);
            found_hi = std::fmax(found_hi, x0 + half);
        }
        const float dy1 = py - y1;
        if(std::fabs(dy1) <= outer) {
            const float half = cap_half_width(outer, inverse_outer, dy1);
            found_lo = std::fmin(found_lo, x1 - half);
            found_hi = std::fmax(found_hi, x1 + half);
        }

        lo = found_lo;
        hi = found_hi;
        return found_hi >= found_lo;
    };

    // Four sub-rows per pixel row. Horizontal-only coverage cannot smooth an
    // almost horizontal road edge: the boundary runs along the row, so every
    // touched pixel is fully covered in x while the row-to-row transition is
    // still a one-pixel stair step. Averaging vertical samples gives shallow
    // diagonals the same graded edge as steep ones.
    constexpr int kSubRows = 4;
    constexpr float kInvSubRows = 1.0F / static_cast<float>(kSubRows);

    for(int y = min_y; y <= max_y; ++y) {
        if(solid) {
            float lo = 0.0F;
            float hi = 0.0F;
            if(!row_span(static_cast<float>(y) + 0.5F, lo, hi)) continue;
            const int first = std::max(0, fast_ceil(lo - 0.5F));
            const int last = std::min(
                MOTO_UI_CANVAS_WIDTH - 1, fast_floor(hi - 0.5F));
            if(last >= first) canvas_fill_span(y, first, last, src);
            continue;
        }

        float spans_lo[kSubRows];
        float spans_hi[kSubRows];
        bool spans_ok[kSubRows];
        float min_lo = 1e30F;
        float max_hi = -1e30F;
        for(int sample = 0; sample < kSubRows; ++sample) {
            const float py = static_cast<float>(y) +
                             (static_cast<float>(sample) + 0.5F) * kInvSubRows;
            spans_ok[sample] = row_span(py, spans_lo[sample], spans_hi[sample]);
            if(spans_ok[sample]) {
                min_lo = std::fmin(min_lo, spans_lo[sample]);
                max_hi = std::fmax(max_hi, spans_hi[sample]);
            }
        }
        if(max_hi < min_lo) continue;

        const int first = std::max(0, fast_floor(min_lo));
        const int last = std::min(
            MOTO_UI_CANVAS_WIDTH - 1, fast_ceil(max_hi) - 1);
        for(int x = first; x <= last; ++x) {
            const float px0 = static_cast<float>(x);
            const float px1 = px0 + 1.0F;
            float coverage = 0.0F;
            for(int sample = 0; sample < kSubRows; ++sample) {
                if(!spans_ok[sample]) continue;
                const float left = std::fmax(px0, spans_lo[sample]);
                const float right = std::fmin(px1, spans_hi[sample]);
                if(right > left) coverage += right - left;
            }
            coverage *= kInvSubRows;
            if(coverage <= 0.0F) continue;
            canvas_put(x, y, src, static_cast<unsigned>(
                (coverage < 1.0F ? coverage : 1.0F) * 255.0F + 0.5F));
        }
    }
}

// Scanline triangle fill with anti-aliased horizontal edges. Footprints are a
// translucent wash, so only the row ends need fractional coverage.
void canvas_triangle(const lv_point_precise_t *points, std::uint16_t src,
                     unsigned opa) {
    const float vx[3] = {static_cast<float>(points[0].x),
                         static_cast<float>(points[1].x),
                         static_cast<float>(points[2].x)};
    const float vy[3] = {static_cast<float>(points[0].y),
                         static_cast<float>(points[1].y),
                         static_cast<float>(points[2].y)};
    const int min_y = std::max(
        canvas_min_y(), static_cast<int>(std::floor(
               std::fmin(std::fmin(vy[0], vy[1]), vy[2]) - 0.5F)));
    const int max_y = std::min(
        canvas_max_y(), static_cast<int>(std::ceil(
               std::fmax(std::fmax(vy[0], vy[1]), vy[2]) - 0.5F)));
    for(int y = min_y; y <= max_y; ++y) {
        const float py = static_cast<float>(y) + 0.5F;
        float crossings[3];
        int count = 0;
        for(int edge = 0; edge < 3; ++edge) {
            const int a = edge;
            const int b = (edge + 1) % 3;
            if((py < vy[a]) == (py < vy[b])) continue;
            crossings[count++] =
                vx[a] + (py - vy[a]) * (vx[b] - vx[a]) / (vy[b] - vy[a]);
        }
        if(count < 2) continue;
        float lo = crossings[0];
        float hi = crossings[0];
        for(int i = 1; i < count; ++i) {
            lo = std::fmin(lo, crossings[i]);
            hi = std::fmax(hi, crossings[i]);
        }
        const int min_x = std::max(0, static_cast<int>(std::floor(lo)));
        const int max_x = std::min(
            MOTO_UI_CANVAS_WIDTH - 1,
            static_cast<int>(std::ceil(hi)) - 1);
        if(opa >= 255U) {
            // Only the two row ends carry fractional coverage; the interior is
            // a plain span fill instead of a per-pixel float blend.
            const int core_first = std::max(
                min_x, static_cast<int>(std::ceil(lo)));
            const int core_last = std::min(
                max_x, static_cast<int>(std::floor(hi)) - 1);
            for(int x = min_x; x < core_first && x <= max_x; ++x) {
                const float right = std::fmin(hi, static_cast<float>(x) + 1.0F);
                const float left = std::fmax(lo, static_cast<float>(x));
                if(right <= left) continue;
                canvas_put(x, y, src, static_cast<unsigned>(
                    (right - left) * 255.0F + 0.5F));
            }
            canvas_fill_span(y, core_first, core_last, src);
            for(int x = std::max(core_last + 1, core_first);
                x <= max_x; ++x) {
                const float right = std::fmin(hi, static_cast<float>(x) + 1.0F);
                const float left = std::fmax(lo, static_cast<float>(x));
                if(right <= left) continue;
                canvas_put(x, y, src, static_cast<unsigned>(
                    (right - left) * 255.0F + 0.5F));
            }
            continue;
        }
        for(int x = min_x; x <= max_x; ++x) {
            const float left = std::fmax(lo, static_cast<float>(x));
            const float right =
                std::fmin(hi, static_cast<float>(x) + 1.0F);
            if(right <= left) continue;
            const unsigned alpha = static_cast<unsigned>(
                (right - left) * static_cast<float>(opa) + 0.5F);
            canvas_put(x, y, src, alpha);
        }
    }
}

// Anti-aliased annulus used for the four recessed bezel rings: LVGL clamps the
// huge border radius to half the square, so each rounded-rect border is a
// circle of radius (466 - 2 * inset) / 2.
//
// The per-pixel sqrt/division comes out to ~11 ms per frame on the device, so
// the coverage of every ring pixel is baked into a table once
// (x << 8 | alpha), bucketed per row so a band can pull only its own rows.
struct RingPixelTable {
    std::uint32_t *entries = nullptr;
    std::uint32_t *row_start = nullptr;
    std::uint32_t count = 0;
};

RingPixelTable ring_table;

template <typename Visitor>
void for_each_ring_pixel(Visitor &&visit) {
    const float cx = MOTO_UI_CANVAS_WIDTH * 0.5F;
    const float cy = MOTO_UI_CANVAS_HEIGHT * 0.5F;
    for(int band = 0; band < 4; ++band) {
        const float inset = static_cast<float>(band * px(4));
        const float outer_radius =
            (static_cast<float>(MOTO_UI_CANVAS_WIDTH) - 2.0F * inset) * 0.5F;
        const float width = static_cast<float>(px(5));
        const float inner = outer_radius - width;
        const float opa = static_cast<float>(26 - band * 6);
        const int min_y = std::max(
            0, static_cast<int>(std::ceil(cy - outer_radius - 0.5F)));
        const int max_y = std::min(
            MOTO_UI_CANVAS_HEIGHT - 1,
            static_cast<int>(std::floor(cy + outer_radius + 0.5F)));
        for(int y = min_y; y <= max_y; ++y) {
            const float dy = static_cast<float>(y) + 0.5F - cy;
            const float radial_squared = outer_radius * outer_radius - dy * dy;
            if(radial_squared <= 0.0F) continue;
            const float half_span = std::sqrt(radial_squared);
            for(int side = -1; side <= 1; side += 2) {
                const float centre = cx + static_cast<float>(side) * half_span;
                const int min_x = std::max(
                    0, static_cast<int>(std::floor(centre - width - 1.5F)));
                const int max_x = std::min(
                    MOTO_UI_CANVAS_WIDTH - 1,
                    static_cast<int>(std::ceil(centre + 1.5F)));
                for(int x = min_x; x <= max_x; ++x) {
                    const float dx = static_cast<float>(x) + 0.5F - cx;
                    const float distance = std::sqrt(dx * dx + dy * dy);
                    const float outside = std::clamp(
                        outer_radius + 0.5F - distance, 0.0F, 1.0F);
                    const float inside =
                        std::clamp(distance - inner + 0.5F, 0.0F, 1.0F);
                    const unsigned alpha = static_cast<unsigned>(
                        outside * inside * opa + 0.5F);
                    if(alpha == 0) continue;
                    visit(y, x, alpha);
                }
            }
        }
    }
}

void build_ring_alpha_q() {
    std::memset(ring_alpha_q, 0, sizeof(ring_alpha_q));
    if(ring_table.entries == nullptr) return;
    constexpr std::size_t kBlocks =
        static_cast<std::size_t>(kRingQCols) * kRingQRows;
    auto *sums = static_cast<std::uint32_t *>(heap_caps_malloc(
        kBlocks * sizeof(std::uint32_t), MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    if(sums == nullptr) return;
    std::memset(sums, 0, kBlocks * sizeof(std::uint32_t));
    for_each_ring_pixel([&](int y, int x, unsigned alpha) {
        sums[(y >> kRingQShift) * kRingQCols + (x >> kRingQShift)] += alpha;
    });
    constexpr int kBlock = 1 << kRingQShift;
    for(int qy = 0; qy < kRingQRows; ++qy) {
        const int rows =
            std::min(kBlock, MOTO_UI_CANVAS_HEIGHT - (qy << kRingQShift));
        for(int qx = 0; qx < kRingQCols; ++qx) {
            const int cols =
                std::min(kBlock, MOTO_UI_CANVAS_WIDTH - (qx << kRingQShift));
            const std::uint32_t area =
                static_cast<std::uint32_t>(rows * cols);
            ring_alpha_q[qy * kRingQCols + qx] = static_cast<std::uint8_t>(
                (sums[qy * kRingQCols + qx] + area / 2U) / area);
        }
    }
    heap_caps_free(sums);
    ring_alpha_q_ready = true;
}

bool build_ring_table() {
    if(ring_table.entries != nullptr) return true;
    constexpr std::uint32_t kCapacity = 64U * 1024U;
    auto *entries = static_cast<std::uint32_t *>(
        heap_caps_malloc(kCapacity * sizeof(std::uint32_t),
                         MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    if(entries == nullptr) return false;
    auto *row_start = static_cast<std::uint32_t *>(
        heap_caps_malloc((MOTO_UI_CANVAS_HEIGHT + 1) * sizeof(std::uint32_t),
                         MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    if(row_start == nullptr) {
        heap_caps_free(entries);
        return false;
    }
    std::memset(row_start, 0,
                (MOTO_UI_CANVAS_HEIGHT + 1) * sizeof(std::uint32_t));
    std::uint32_t total = 0;
    for_each_ring_pixel([&](int y, int, unsigned) {
        ++row_start[y + 1];
        ++total;
    });
    if(total > kCapacity) {
        ESP_LOGW("moto_ui", "ring table overflow");
        total = kCapacity;
    }
    for(int y = 0; y < MOTO_UI_CANVAS_HEIGHT; ++y) {
        row_start[y + 1] += row_start[y];
    }
    std::uint32_t *cursor = static_cast<std::uint32_t *>(
        heap_caps_malloc((MOTO_UI_CANVAS_HEIGHT + 1) * sizeof(std::uint32_t),
                         MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT));
    if(cursor == nullptr) {
        heap_caps_free(entries);
        heap_caps_free(row_start);
        return false;
    }
    std::memcpy(cursor, row_start,
                (MOTO_UI_CANVAS_HEIGHT + 1) * sizeof(std::uint32_t));
    for_each_ring_pixel([&](int y, int x, unsigned alpha) {
        if(cursor[y] >= row_start[y + 1]) return;
        entries[cursor[y]++] = static_cast<std::uint32_t>(x) << 8 | alpha;
    });
    heap_caps_free(cursor);
    ring_table.entries = entries;
    ring_table.row_start = row_start;
    ring_table.count = total;
    return true;
}

void canvas_rings() {
    if(ring_table.entries == nullptr) return;
    const std::uint32_t *entries = ring_table.entries;
    const int first_row = std::max(canvas_min_y(), 0);
    const int last_row = std::min(canvas_max_y(), MOTO_UI_CANVAS_HEIGHT - 1);
    for(int y = first_row; y <= last_row; ++y) {
        std::uint16_t *row = canvas_row(y);
        const std::uint32_t end = ring_table.row_start[y + 1];
        for(std::uint32_t i = ring_table.row_start[y]; i < end; ++i) {
            const std::uint32_t entry = entries[i];
            const unsigned inverse = 255U - (entry & 0xFFU);
            std::uint16_t &pixel = row[entry >> 8];
            const std::uint16_t native = canvas_swapped(pixel);
            const unsigned r =
                (((native >> 11) & 0x1FU) * inverse * 257U) >> 16;
            const unsigned g =
                (((native >> 5) & 0x3FU) * inverse * 257U) >> 16;
            const unsigned b = ((native & 0x1FU) * inverse * 257U) >> 16;
            pixel = canvas_swapped(
                static_cast<std::uint16_t>((r << 11) | (g << 5) | b));
        }
    }
}

// The ring pass blends black over whatever the map left there, so it is not
// idempotent: painting it again over its own output compounds the tint. The
// ring band is therefore reset to the background before the geometry pass.
void canvas_reset_ring_pixels(std::uint16_t background) {
    if(ring_table.entries == nullptr) return;
    const std::uint32_t *entries = ring_table.entries;
    const int first_row = std::max(canvas_min_y(), 0);
    const int last_row = std::min(canvas_max_y(), MOTO_UI_CANVAS_HEIGHT - 1);
    for(int y = first_row; y <= last_row; ++y) {
        std::uint16_t *row = canvas_row(y);
        const std::uint32_t end = ring_table.row_start[y + 1];
        for(std::uint32_t i = ring_table.row_start[y]; i < end; ++i) {
            row[entries[i] >> 8] = background;
        }
    }
}

bool map_canvas_init() {
    if(map_canvas.pixels != nullptr) return true;
    constexpr std::uint32_t kBytes =
        static_cast<std::uint32_t>(MOTO_UI_CANVAS_WIDTH) *
        static_cast<std::uint32_t>(MOTO_UI_CANVAS_HEIGHT) * 2U;
    auto *pixels = static_cast<std::uint16_t *>(
        heap_caps_malloc(kBytes, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    if(pixels == nullptr) return false;
    map_canvas.pixels = pixels;
    lv_image_dsc_t &dsc = map_canvas.dsc;
    dsc.header.magic = LV_IMAGE_HEADER_MAGIC;
    dsc.header.cf = LV_COLOR_FORMAT_RGB565_SWAPPED;
    dsc.header.w = MOTO_UI_CANVAS_WIDTH;
    dsc.header.h = MOTO_UI_CANVAS_HEIGHT;
    dsc.header.stride = MOTO_UI_CANVAS_WIDTH * 2U;
    dsc.data_size = kBytes;
    dsc.data = reinterpret_cast<const std::uint8_t *>(pixels);
    build_ring_table();
    return true;
}

// Everything the canvas pixels depend on. The map surface is also redrawn when
// objects above it invalidate overlapping areas, so the rasteriser must not
// run unless the inputs really changed.
//
// Split in two: the structure (visibility, palette, spans, triangle topology)
// and the point positions. When only the positions move, the renderer erases
// the previous frame's geometry instead of clearing the whole 455 KB face.
std::uint32_t map_canvas_structure() {
    std::uint32_t hash = 2166136261U;
    const auto mix = [&hash](std::uint32_t value) {
        hash = (hash ^ value) * 16777619U;
    };
    mix(nav_map_visible ? 1U : 0U);
    mix(static_cast<std::uint32_t>(nav_style_effective));
    mix(lv_color_to_u16(nav_map_road));
    mix(lv_color_to_u16(nav_map_land));
    mix(lv_color_to_u16(nav_route_ink));
    mix(lv_color_to_u16(nav_route_shadow_ink));
    mix(lv_color_to_u16(
        lv_obj_get_style_bg_color(ui.screen, LV_PART_MAIN)));
    mix(ui.nav_road_point_count);
    mix(ui.nav_road_polyline_count);
    mix(ui.nav_route_point_count);
    mix(ui.nav_building_point_count);
    mix(ui.nav_building_footprint_count);
    for(std::uint8_t i = 0; i < ui.nav_road_polyline_count; ++i) {
        mix(ui.nav_road_spans[i].first_point_index);
        mix(ui.nav_road_spans[i].point_count);
        mix(ui.nav_road_spans[i].road_class);
    }
    for(std::uint8_t i = 0; i < ui.nav_building_footprint_count; ++i) {
        mix(ui.nav_building_spans[i].first_point_index);
        mix(ui.nav_building_spans[i].point_count);
        mix(ui.nav_building_spans[i].building_class);
        const MapPolyline &poly = ui.nav_building_lines[i];
        mix(poly.triangle_index_count);
        for(std::uint16_t t = 0; t < poly.triangle_index_count; ++t) {
            mix(poly.triangles[t]);
        }
    }
    return hash;
}

std::uint32_t map_canvas_signature(std::uint32_t structure) {
    std::uint32_t hash = structure;
    const auto mix = [&hash](std::uint32_t value) {
        hash = (hash ^ value) * 16777619U;
    };
    for(std::uint8_t i = 0; i < ui.nav_road_point_count; ++i) {
        mix(static_cast<std::uint32_t>(ui.nav_road_points[i].x));
        mix(static_cast<std::uint32_t>(ui.nav_road_points[i].y));
    }
    for(std::uint8_t i = 0; i < ui.nav_route_point_count; ++i) {
        mix(static_cast<std::uint32_t>(ui.nav_route_points[i].x));
        mix(static_cast<std::uint32_t>(ui.nav_route_points[i].y));
    }
    for(std::uint8_t i = 0; i < ui.nav_building_point_count; ++i) {
        mix(static_cast<std::uint32_t>(ui.nav_building_points[i].x));
        mix(static_cast<std::uint32_t>(ui.nav_building_points[i].y));
    }
    return hash;
}

// Geometry of the frame that is currently in the canvas, so the next raster
// pass can repaint just those shapes with the background colour.
struct MapCanvasHistory {
    bool valid = false;
    std::uint32_t structure = 0;
    std::uint8_t road_point_count = 0;
    std::uint8_t route_point_count = 0;
    lv_point_precise_t road[MOTO_UI_ROAD_POINT_CAPACITY];
    lv_point_precise_t route[MOTO_UI_ROUTE_POINT_CAPACITY];
    // Footprint polygons share one array and include per-footprint closing
    // points, so the whole pool is kept.
    static constexpr int kBuildings =
        MOTO_UI_BUILDING_POINT_CAPACITY + MOTO_UI_BUILDING_FOOTPRINT_CAPACITY;
    lv_point_precise_t building[kBuildings];
};

MapCanvasHistory map_history;

void canvas_fill(std::uint16_t background) {
    // 32-bit stores halve the memory transactions, which dominate a
    // full-canvas refresh.
    const std::uint32_t background_pair =
        static_cast<std::uint32_t>(background) |
        (static_cast<std::uint32_t>(background) << 16);
    auto *words = reinterpret_cast<std::uint32_t *>(canvas_target.pixels);
    constexpr int kWordsPerRow = MOTO_UI_CANVAS_WIDTH / 2;
    static_assert(MOTO_UI_CANVAS_WIDTH % 2 == 0, "row must fill 32-bit words");
    std::fill(words, words + kWordsPerRow * canvas_target.rows,
              background_pair);
}

void canvas_fill_blocks(std::uint16_t background) {
    std::uint16_t table[256];
    const std::uint16_t native = canvas_swapped(background);
    for(int a = 0; a < 256; ++a) {
        table[a] = canvas_swapped(canvas_darken(native, static_cast<unsigned>(a)));
    }
    constexpr int kBlock = 1 << kRingQShift;
    for(int y = canvas_min_y(); y <= canvas_max_y(); ++y) {
        std::uint16_t *row = canvas_row(y);
        const std::uint8_t *const rrow =
            ring_alpha_q + (y >> kRingQShift) * kRingQCols;
        int x = 0;
        for(int qx = 0; qx < kRingQCols; ++qx) {
            const std::uint16_t value = table[rrow[qx]];
            const int run = std::min(kBlock, MOTO_UI_CANVAS_WIDTH - x);
            if(run == kBlock && (x & 1) == 0) {
                // Two 32-bit stores cover a whole block.
                const std::uint32_t pair =
                    static_cast<std::uint32_t>(value) |
                    (static_cast<std::uint32_t>(value) << 16);
                auto *words = reinterpret_cast<std::uint32_t *>(row + x);
                words[0] = pair;
                words[1] = pair;
            } else {
                for(int i = 0; i < run; ++i) row[x + i] = value;
            }
            x += run;
        }
    }
}

float canvas_road_radius(const moto_ui_polyline_span_t &span) {
    return static_cast<float>(px(span.road_class <= 2U ? 6.4 : 3.4)) * 0.5F;
}

// Repaints the previous frame's shapes with the background. Solid capsules are
// a pixel wider than the drawn ones so the old anti-aliased fringe is covered;
// the overlap lands on pixels whose original alpha was near zero.
void map_canvas_erase_previous(std::uint16_t background) {
    for(std::uint8_t footprint = 0;
        footprint < ui.nav_building_footprint_count; ++footprint) {
        const MapPolyline &poly = ui.nav_building_lines[footprint];
        if(poly.points == nullptr) continue;
        // Triangle indices are relative to the polygon's start inside the
        // packed point pool; the history mirrors that pool one to one.
        const std::ptrdiff_t base = poly.points - ui.nav_building_points;
        if(base < 0 || base >= MapCanvasHistory::kBuildings) continue;
        for(std::uint16_t i = 0; i < poly.triangle_index_count; i += 3) {
            const std::ptrdiff_t a = base + poly.triangles[i];
            const std::ptrdiff_t b = base + poly.triangles[i + 1];
            const std::ptrdiff_t c = base + poly.triangles[i + 2];
            if(a >= MapCanvasHistory::kBuildings ||
               b >= MapCanvasHistory::kBuildings ||
               c >= MapCanvasHistory::kBuildings) {
                continue;
            }
            lv_point_precise_t triangle[3] = {
                map_history.building[a], map_history.building[b],
                map_history.building[c]};
            canvas_triangle(triangle, background, 255);
        }
    }

    if(map_history.road_point_count >= 2) {
        for(std::uint8_t polyline = 0;
            polyline < ui.nav_road_polyline_count; ++polyline) {
            const moto_ui_polyline_span_t span = ui.nav_road_spans[polyline];
            if(span.point_count < 2) continue;
            const std::uint16_t first = span.first_point_index;
            const std::uint16_t last = static_cast<std::uint16_t>(
                std::min<int>(first + span.point_count,
                              map_history.road_point_count));
            if(last <= first + 1) continue;
            const float radius = canvas_road_radius(span);
            for(std::uint16_t i = first + 1; i < last; ++i) {
                canvas_capsule(
                    static_cast<float>(map_history.road[i - 1].x),
                    static_cast<float>(map_history.road[i - 1].y),
                    static_cast<float>(map_history.road[i].x),
                    static_cast<float>(map_history.road[i].y), radius,
                    background, true);
            }
        }
    }

    if(map_history.route_point_count >= 2) {
        // One pass wide enough for the shadow also covers the ink stroke.
        constexpr float kRouteEraseRadius = 6.5F;
        for(std::uint8_t i = 1; i < map_history.route_point_count; ++i) {
            canvas_capsule(
                static_cast<float>(map_history.route[i - 1].x),
                static_cast<float>(map_history.route[i - 1].y),
                static_cast<float>(map_history.route[i].x),
                static_cast<float>(map_history.route[i].y),
                kRouteEraseRadius, background, true);
        }
    }
}

// Footprints, streets, route and the bezel rings. `opaque_land` bakes the
// translucent land wash into one flat colour: the compositor always repaints
// from a cleared background, so the per-pixel blend of the wash is pure
// overhead there.
//
// The streets and the route are collected once per frame and replayed per band.
// The compositor draws twenty bands, and a capsule that misses the band still
// paid for its whole setup (a square root and five divisions) before bailing
// out; replaying a pre-screened list costs two comparisons instead.
struct GeoSegment {
    float x0, y0, x1, y1;
    float radius;
    std::uint16_t color;
    std::int16_t y_min, y_max;
};

constexpr int kGeoSegmentCapacity = 320;
GeoSegment geo_segments[kGeoSegmentCapacity];
int geo_segment_count;
int geo_route_start;

void geo_collect() {
    geo_segment_count = 0;
    geo_route_start = 0;
    if(!nav_map_visible) return;

    const auto push = [](float x0, float y0, float x1, float y1, float radius,
                         std::uint16_t color) {
        if(geo_segment_count >= kGeoSegmentCapacity) return;
        GeoSegment &segment = geo_segments[geo_segment_count++];
        segment.x0 = x0;
        segment.y0 = y0;
        segment.x1 = x1;
        segment.y1 = y1;
        segment.radius = radius;
        segment.color = color;
        const float reach = radius + 1.0F;
        segment.y_min = static_cast<std::int16_t>(std::max(
            0.0F, std::floor(std::fmin(y0, y1) - reach)));
        segment.y_max = static_cast<std::int16_t>(std::min(
            static_cast<float>(MOTO_UI_CANVAS_HEIGHT - 1),
            std::ceil(std::fmax(y0, y1) + reach)));
    };

    if(ui.nav_road_polyline_count != 0 && ui.nav_road_point_count >= 2) {
        const std::uint16_t road = canvas_pixel(nav_map_road);
        for(std::uint8_t polyline = 0;
            polyline < ui.nav_road_polyline_count; ++polyline) {
            const moto_ui_polyline_span_t span = ui.nav_road_spans[polyline];
            if(span.point_count < 2) continue;
            const std::uint16_t first = span.first_point_index;
            const std::uint16_t last = static_cast<std::uint16_t>(
                std::min<int>(first + span.point_count,
                              ui.nav_road_point_count));
            if(last <= first + 1) continue;
            const float radius = canvas_road_radius(span);
            for(std::uint16_t i = first + 1; i < last; ++i) {
                push(static_cast<float>(ui.nav_road_points[i - 1].x),
                     static_cast<float>(ui.nav_road_points[i - 1].y),
                     static_cast<float>(ui.nav_road_points[i].x),
                     static_cast<float>(ui.nav_road_points[i].y), radius, road);
            }
        }
    }

    geo_route_start = geo_segment_count;

    if(ui.nav_route_point_count >= 2) {
        const std::uint16_t shadow = canvas_pixel(nav_route_shadow_ink);
        const std::uint16_t ink = canvas_pixel(nav_route_ink);
        for(int pass = 0; pass < 2; ++pass) {
            const std::uint16_t color = pass == 0 ? shadow : ink;
            const float radius = static_cast<float>(
                pass == 0 ? nav_route_shadow_width : nav_route_width) * 0.5F;
            for(std::uint8_t i = 1; i < ui.nav_route_point_count; ++i) {
                push(static_cast<float>(ui.nav_route_points[i - 1].x),
                     static_cast<float>(ui.nav_route_points[i - 1].y),
                     static_cast<float>(ui.nav_route_points[i].x),
                     static_cast<float>(ui.nav_route_points[i].y), radius,
                     color);
            }
        }
    }
}

void map_render_geometry(bool opaque_land) {
    if(!nav_map_visible) return;

    if((nav_style_effective & 3) == 3) {
        const std::uint16_t map_background = canvas_pixel(nav_palette.map_background);
        const int first_y = std::max(canvas_min_y(), 130);
        const int last_y = std::min(canvas_max_y(), 322);
        for(int y = first_y; y <= last_y; ++y) {
            canvas_fill_span(y, 137, 329, map_background);
        }
    }

    if(ui.nav_building_footprint_count != 0) {
        const std::uint16_t background =
            canvas_pixel(lv_obj_get_style_bg_color(ui.screen, LV_PART_MAIN));
        const std::uint16_t land = canvas_pixel(nav_map_land);
        const std::uint16_t fill = opaque_land
            ? canvas_swapped(canvas_mix(canvas_swapped(background),
                                        canvas_swapped(land), 140U))
            : land;
        const unsigned opa = opaque_land ? 255U : 140U;
        for(std::uint8_t footprint = 0;
            footprint < ui.nav_building_footprint_count; ++footprint) {
            const MapPolyline &poly = ui.nav_building_lines[footprint];
            if(poly.points == nullptr) continue;
            for(std::uint16_t i = 0; i < poly.triangle_index_count;
                i += 3) {
                lv_point_precise_t triangle[3];
                triangle[0] = poly.points[poly.triangles[i]];
                triangle[1] = poly.points[poly.triangles[i + 1]];
                triangle[2] = poly.points[poly.triangles[i + 2]];
                canvas_triangle(triangle, fill, opa);
            }
        }
    }

    const int band_min = canvas_min_y();
    const int band_max = canvas_max_y();
    for(int i = 0; i < geo_route_start; ++i) {
        const GeoSegment &segment = geo_segments[i];
        if(segment.y_max < band_min || segment.y_min > band_max) continue;
        canvas_capsule(segment.x0, segment.y0, segment.x1, segment.y1,
                       segment.radius, segment.color);
    }

    for(int i = geo_route_start; i < geo_segment_count; ++i) {
        const GeoSegment &segment = geo_segments[i];
        if(segment.y_max < band_min || segment.y_min > band_max) continue;
        canvas_capsule(segment.x0, segment.y0, segment.x1, segment.y1,
                       segment.radius, segment.color);
    }

    // In compositor mode the rings are part of the background fill, which
    // already visits every pixel.
    if(!opaque_land) canvas_rings();
}

void map_canvas_render() {
    canvas_target.pixels = map_canvas.pixels;
    canvas_target.origin_y = 0;
    canvas_target.rows = MOTO_UI_CANVAS_HEIGHT;
    const std::uint16_t background =
        canvas_pixel(lv_obj_get_style_bg_color(ui.screen, LV_PART_MAIN));
    const std::uint32_t structure = map_canvas_structure();
    const bool erasing = map_history.valid && structure == map_history.structure;
    if(erasing) {
        canvas_reset_ring_pixels(background);
        map_canvas_erase_previous(background);
    } else {
        canvas_fill(background);
    }
    map_history.valid = false;
    if(!nav_map_visible) return;

    geo_collect();
    map_render_geometry(false);

    map_history.road_point_count = ui.nav_road_point_count;
    map_history.route_point_count = ui.nav_route_point_count;
    std::memcpy(map_history.road, ui.nav_road_points,
                sizeof(lv_point_precise_t) * ui.nav_road_point_count);
    std::memcpy(map_history.route, ui.nav_route_points,
                sizeof(lv_point_precise_t) * ui.nav_route_point_count);
    std::memcpy(map_history.building, ui.nav_building_points,
                sizeof(map_history.building));
    map_history.structure = structure;
    map_history.valid = true;
}

void map_canvas_draw(lv_layer_t *layer) {
    lv_draw_image_dsc_t image;
    lv_draw_image_dsc_init(&image);
    image.src = &map_canvas.dsc;
    image.opa = LV_OPA_COVER;
    const lv_area_t coords = {0, 0, MOTO_UI_CANVAS_WIDTH - 1,
                              MOTO_UI_CANVAS_HEIGHT - 1};
    lv_draw_image(layer, &image, &coords);
}
#endif  // ESP_PLATFORM

// One surface draws the whole street network, route and footprints. With a
// single object the renderer pays per-object setup once per frame instead of
// once per road per vertical strip, which was the dominant cost of a moving
// map.
void draw_map_surface(lv_event_t *event) {
    PROF_T0();
    if(lv_event_get_code(event) != LV_EVENT_DRAW_MAIN || !nav_map_visible) {
        return;
    }
#if defined(ESP_PLATFORM)
    // Rasterise into the persistent canvas and let LVGL blit it. If PSRAM is
    // exhausted, fall through to the LVGL vector path below.
    if(map_canvas_init()) {
        const std::int64_t raster_start = prof_now();
        const std::uint32_t structure = map_canvas_structure();
        const std::uint32_t signature = map_canvas_signature(structure);
        if(!map_canvas.rendered || signature != map_canvas.signature) {
            map_canvas_render();
            map_canvas.signature = signature;
            map_canvas.rendered = true;
            ++prof_map_renders;
        }
        prof_us[4] +=
            static_cast<std::uint64_t>(prof_now() - raster_start);
        map_canvas_draw(lv_event_get_layer(event));
        PROF_ADD(0);
        return;
    }
    ESP_LOGW("moto_ui", "map canvas allocation failed; using vector map");
#endif
    lv_layer_t *layer = lv_event_get_layer(event);
    lv_obj_t *object = lv_event_get_target_obj(event);
    lv_area_t object_area;
    lv_obj_get_coords(object, &object_area);

    if((nav_style_effective & 3) == 3) {
        lv_draw_rect_dsc_t map_background;
        lv_draw_rect_dsc_init(&map_background);
        map_background.radius = LV_RADIUS_CIRCLE;
        map_background.bg_color = nav_palette.map_background;
        map_background.bg_opa = LV_OPA_COVER;
        map_background.border_opa = LV_OPA_TRANSP;
        const lv_area_t circle{137,130,329,322};
        lv_draw_rect(layer, &map_background, &circle);
    }

    // Footprints are a translucent land wash with no outline, matching the
    // phone mirror.
    if(ui.nav_building_footprint_count != 0) {
        lv_draw_triangle_dsc_t fill;
        lv_draw_triangle_dsc_init(&fill);
        fill.color = nav_map_land;
        fill.opa = 140;
        for(std::uint8_t footprint = 0;
            footprint < ui.nav_building_footprint_count; ++footprint) {
            const MapPolyline &poly = ui.nav_building_lines[footprint];
            for(std::uint16_t i = 0; i < poly.triangle_index_count; i += 3) {
                for(int corner = 0; corner < 3; ++corner) {
                    fill.p[corner] = poly.points[poly.triangles[i + corner]];
                    fill.p[corner].x += object_area.x1;
                    fill.p[corner].y += object_area.y1;
                }
                lv_draw_triangle(layer, &fill);
            }
        }
    }

    // Submit one draw task per polyline instead of one per segment. LVGL copies
    // the point array and rasterises the same segments, but the per-task area
    // setup and clipping that dominated the 40 Hz moving map disappear.
    static lv_point_precise_t map_draw_points[MOTO_UI_ROAD_POINT_CAPACITY];
    if(ui.nav_road_polyline_count != 0 && ui.nav_road_point_count >= 2) {
        for(std::uint8_t polyline = 0;
            polyline < ui.nav_road_polyline_count; ++polyline) {
            const moto_ui_polyline_span_t span = ui.nav_road_spans[polyline];
            if(span.point_count < 2) continue;
            const bool major = span.road_class <= 2U;
            const std::uint16_t first = span.first_point_index;
            const std::uint16_t last = static_cast<std::uint16_t>(
                std::min<int>(first + span.point_count, ui.nav_road_point_count));
            if(last <= first + 1) continue;
            const std::uint16_t count =
                static_cast<std::uint16_t>(last - first);
            for(std::uint16_t i = 0; i < count; ++i) {
                map_draw_points[i] = ui.nav_road_points[first + i];
                map_draw_points[i].x += object_area.x1;
                map_draw_points[i].y += object_area.y1;
            }
            lv_draw_line_dsc_t line;
            lv_draw_line_dsc_init(&line);
            line.base.layer = layer;
            line.color = nav_map_road;
            line.width = static_cast<int>(px(major ? 6.4 : 3.4));
            line.round_start = 1;
            line.round_end = 1;
            line.points = map_draw_points;
            line.point_cnt = count;
            draw_map_line(layer, line);
        }
    }

    if(ui.nav_route_point_count >= 2) {
        for(std::uint8_t i = 0; i < ui.nav_route_point_count; ++i) {
            map_draw_points[i] = ui.nav_route_points[i];
            map_draw_points[i].x += object_area.x1;
            map_draw_points[i].y += object_area.y1;
        }
        const auto draw_route = [&](lv_color_t color, int width) {
            lv_draw_line_dsc_t line;
            lv_draw_line_dsc_init(&line);
            line.base.layer = layer;
            line.color = color;
            line.width = width;
            line.round_start = 1;
            line.round_end = 1;
            line.points = map_draw_points;
            line.point_cnt = ui.nav_route_point_count;
            draw_map_line(layer, line);
        };
        draw_route(nav_route_shadow_ink, nav_route_shadow_width);
        draw_route(nav_route_ink, nav_route_width);
    }

    // Recessed-glass edge: four concentric anti-aliased borders approximate a
    // soft inner shadow around the bezel. Cheaper than a baked full-screen
    // mask and gives the flat map a little depth.
    for(int band = 0; band < 4; ++band) {
        lv_draw_rect_dsc_t shade;
        lv_draw_rect_dsc_init(&shade);
        shade.bg_opa = LV_OPA_TRANSP;
        shade.border_color = lv_color_black();
        shade.border_opa = static_cast<lv_opa_t>(26 - band * 6);
        shade.border_width = px(5);
        shade.radius = px(233) - band * px(4);
        lv_area_t ring = object_area;
        const int inset = band * px(4);
        ring.x1 += inset;
        ring.y1 += inset;
        ring.x2 -= inset;
        ring.y2 -= inset;
        lv_draw_rect(layer, &shade, &ring);
    }
    PROF_ADD(0);
}

lv_obj_t *create_map_polyline(lv_obj_t *parent, MapPolyline &polyline) {
    lv_obj_t *object = lv_obj_create(parent);
    lv_obj_remove_style_all(object);
    lv_obj_remove_flag(object, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_remove_flag(object, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_set_user_data(object, &polyline);
    lv_obj_add_event_cb(object, draw_map_polyline, LV_EVENT_ALL, &polyline);
    return object;
}

void set_map_polyline_points(lv_obj_t *object, const lv_point_precise_t *points,
                            std::uint16_t count) {
    auto *polyline = static_cast<MapPolyline *>(lv_obj_get_user_data(object));
    polyline->points = points;
    polyline->count = count;
    lv_obj_invalidate(object);
}

lv_point_precise_t map_point(float x, float y) {
    const float dx = x - px(180), dy = y - px(196);
    return {
        static_cast<lv_value_precise_t>(std::lround(px(180) + ui.map_pan_x +
                                         dx * ui.map_cos - dy * ui.map_sin)),
        static_cast<lv_value_precise_t>(std::lround(px(196) + ui.map_pan_y + ui.map_ahead_y +
                                         dx * ui.map_sin + dy * ui.map_cos))
    };
}

// Pick up to three named streets from the current window, anchored at the
// point closest to the rider. Names are deduplicated so a long road split into
// several polylines still produces one label.
void rebuild_road_labels() {
    ui.nav_road_label_count = 0;
    for(std::uint8_t label = 0; label < 3; ++label) {
        if(ui.nav_road_name_labels[label])
            lv_obj_add_flag(ui.nav_road_name_labels[label], LV_OBJ_FLAG_HIDDEN);
    }
    if(ui.nav_road_point_count < 2 || ui.nav_road_polyline_count == 0) return;
    char used[3][32]{};
    float chosen_x[3]{};
    float chosen_y[3]{};
    const float focus_x = px(180), focus_y = px(196);
    for(std::uint8_t span_index = 0;
        span_index < ui.nav_road_polyline_count &&
        ui.nav_road_label_count < 3; ++span_index) {
        const moto_ui_polyline_span_t &span = ui.nav_road_spans[span_index];
        if(span.name[0] == '\0' || span.point_count < 2) continue;
        // The bottom banner already shows the current road; don't repeat the
        // same name on the map as a second, overlapping label.
        const char *banner =
            ui.nav_street ? lv_label_get_text(ui.nav_street) : nullptr;
        if(banner != nullptr && banner[0] != '\0' &&
           std::strcmp(banner, span.name) == 0) continue;
        bool duplicate = false;
        for(std::uint8_t i = 0; i < ui.nav_road_label_count; ++i)
            duplicate = duplicate || std::strcmp(used[i], span.name) == 0;
        if(duplicate) continue;
        float best = std::numeric_limits<float>::max();
        float anchor_x = focus_x;
        float anchor_y = focus_y;
        for(std::uint8_t index = 1; index < span.point_count; ++index) {
            const std::uint16_t start_index =
                static_cast<std::uint16_t>(span.first_point_index + index - 1);
            const std::uint16_t end_index = static_cast<std::uint16_t>(start_index + 1);
            if(end_index >= ui.nav_road_point_count) break;
            const float ax = ui.nav_road_x[start_index] - focus_x;
            const float ay = ui.nav_road_y[start_index] - focus_y;
            const float bx = ui.nav_road_x[end_index] - focus_x;
            const float by = ui.nav_road_y[end_index] - focus_y;
            const float dx = bx - ax;
            const float dy = by - ay;
            const float length_squared = dx * dx + dy * dy;
            const float t = length_squared == 0
                ? 0
                : std::clamp(-(ax * dx + ay * dy) / length_squared, 0.0F, 1.0F);
            const float closest_x = ax + t * dx;
            const float closest_y = ay + t * dy;
            const float distance = closest_x * closest_x + closest_y * closest_y;
            if(distance < best) {
                best = distance;
                anchor_x = focus_x + closest_x;
                anchor_y = focus_y + closest_y;
            }
        }
        // Anything farther than half the canvas is not a readable neighbour.
        if(best > px(185) * px(185)) continue;
        // Skip labels that would sit on top of an already chosen name. Two
        // parallel or crossing streets often share almost the same anchor.
        bool collides = false;
        for(std::uint8_t i = 0; i < ui.nav_road_label_count; ++i) {
            collides = collides ||
                (std::abs(anchor_x - chosen_x[i]) < px(110) &&
                 std::abs(anchor_y - chosen_y[i]) < px(30));
        }
        if(collides) continue;
        const std::uint8_t label = ui.nav_road_label_count++;
        ui.nav_road_label_span[label] = span_index;
        ui.nav_road_label_x[label] = anchor_x;
        ui.nav_road_label_y[label] = anchor_y;
        chosen_x[label] = anchor_x;
        chosen_y[label] = anchor_y;
        std::snprintf(used[label], sizeof(used[label]), "%s", span.name);
    }
}

void position_road_labels() {
    const float limit = px(205);
    // The reference layouts carry one deliberately placed road caption. Loose
    // map labels would collide with the fixed capsules and the circular map.
    const bool map_hidden = true;
    struct LabelRect { int32_t x1, y1, x2, y2; };
    LabelRect placed[3]{};
    std::uint8_t placed_count = 0;
    for(std::uint8_t label = 0; label < 3; ++label) {
        lv_obj_t *object = ui.nav_road_name_labels[label];
        if(!object) continue;
        if(map_hidden || label >= ui.nav_road_label_count) {
            lv_obj_add_flag(object, LV_OBJ_FLAG_HIDDEN);
            continue;
        }
        const moto_ui_polyline_span_t &span =
            ui.nav_road_spans[ui.nav_road_label_span[label]];
        if(lv_label_get_text(object)[0] == '\0' ||
           std::strcmp(lv_label_get_text(object), span.name) != 0) {
            lv_label_set_text(object, span.name);
            lv_obj_update_layout(object);
        }
        const auto [x, y] = map_point(ui.nav_road_label_x[label],
                                      ui.nav_road_label_y[label]);
        const float dx = x - px(233), dy = y - px(233);
        if(dx * dx + dy * dy > limit * limit) {
            lv_obj_add_flag(object, LV_OBJ_FLAG_HIDDEN);
            continue;
        }
        lv_obj_remove_flag(object, LV_OBJ_FLAG_HIDDEN);
        const int32_t width = lv_obj_get_width(object);
        const int32_t height = lv_obj_get_height(object);
        // Scale around the label centre so the enlarged text stays anchored
        // where it was measured.
        lv_obj_set_style_transform_pivot_x(object, width / 2, 0);
        lv_obj_set_style_transform_pivot_y(object, height / 2, 0);
        // Sit clearly above the road; the label is about 38 px tall.
        int32_t label_y = static_cast<int32_t>(y) - height / 2 - px(24);
        if(label_y < px(6)) {
            label_y = static_cast<int32_t>(y) + height / 2 + px(24);
        }
        constexpr int32_t scale = 547;
        const int32_t visual_width = width * scale / 256;
        const int32_t visual_height = height * scale / 256;
        const int32_t left = static_cast<int32_t>(x) - visual_width / 2;
        const int32_t top = label_y + height / 2 - visual_height / 2;
        // Keep clear of the bottom street-name banner and remaining-time pill.
        if(top + visual_height > px(262)) {
            lv_obj_add_flag(object, LV_OBJ_FLAG_HIDDEN);
            continue;
        }
        // Use the real rendered size to reject overlapping names; long street
        // names are much wider than their anchor spacing suggests.
        bool overlaps = false;
        for(std::uint8_t i = 0; i < placed_count; ++i) {
            overlaps = overlaps ||
                !(left + visual_width < placed[i].x1 ||
                  left > placed[i].x2 ||
                  top + visual_height < placed[i].y1 ||
                  top > placed[i].y2);
        }
        if(overlaps) {
            lv_obj_add_flag(object, LV_OBJ_FLAG_HIDDEN);
            continue;
        }
        placed[placed_count++] = {
            left, top, left + visual_width, top + visual_height};
        lv_obj_set_pos(object, static_cast<int32_t>(x) - width / 2, label_y);
    }
}

bool apply_route_geometry_frame(bool rebind_lines = true) {
    if(ui.nav_route_point_count < 2) return false;
    bool pixels_changed = false;
    for(std::uint8_t i = 0; i < ui.nav_route_point_count; ++i) {
        const auto [x, y] = map_point(ui.nav_route_x[i], ui.nav_route_y[i]);
        pixels_changed = pixels_changed || ui.nav_route_points[i].x != x ||
                         ui.nav_route_points[i].y != y;
        ui.nav_route_points[i] = {x, y};
    }
    return pixels_changed || rebind_lines;
}

bool apply_road_geometry_frame(bool rebind_lines = true) {
    if(ui.nav_road_point_count < 2 || ui.nav_road_polyline_count == 0) {
        return false;
    }
    bool pixels_changed = false;
    for(std::uint8_t i = 0; i < ui.nav_road_point_count; ++i) {
        const auto [x, y] = map_point(ui.nav_road_x[i], ui.nav_road_y[i]);
        pixels_changed = pixels_changed || ui.nav_road_points[i].x != x ||
                         ui.nav_road_points[i].y != y;
        ui.nav_road_points[i] = {x, y};
    }
    if(rebind_lines) {
        for(std::uint8_t i = 0; i < ui.nav_road_polyline_count; ++i) {
            const moto_ui_polyline_span_t span = ui.nav_road_spans[i];
            ui.nav_road_lines[i].points =
                &ui.nav_road_points[span.first_point_index];
            ui.nav_road_lines[i].count = span.point_count;
        }
    }
    return pixels_changed || rebind_lines;
}

// Ear clipping preserves L/U-shaped footprints. Compute topology only when
// the map window changes; rotate the same vertices with the existing motion
// interpolation. Degenerate rings keep their outline instead of a fake fill.
std::uint16_t triangulate_footprint(const lv_point_precise_t *points,
                                   std::uint8_t count, std::uint8_t *output) {
    std::uint8_t remaining[MOTO_UI_BUILDING_POINT_CAPACITY];
    const auto cross = [&](std::uint8_t a, std::uint8_t b, std::uint8_t c) {
        const auto x = static_cast<std::int64_t>(points[b].x - points[a].x);
        const auto y = static_cast<std::int64_t>(points[b].y - points[a].y);
        return x * (points[c].y - points[a].y) - y * (points[c].x - points[a].x);
    };
    std::int64_t area = 0;
    for(std::uint8_t i = 0; i < count; ++i) {
        remaining[i] = i;
        area += cross(0, i, static_cast<std::uint8_t>((i + 1) % count));
    }
    if(area == 0) return 0;
    const int winding = area > 0 ? 1 : -1;
    std::uint16_t written = 0;
    for(int length = count; length >= 3;) {
        bool found = false;
        for(int i = 0; i < length; ++i) {
            const auto a = remaining[(i + length - 1) % length];
            const auto b = remaining[i];
            const auto c = remaining[(i + 1) % length];
            const auto turn = winding * cross(a, b, c);
            if(turn < 0) continue;
            if(turn != 0) {
                bool contains_vertex = false;
                for(int k = 0; k < length; ++k) {
                    const auto q = remaining[k];
                    if(q == a || q == b || q == c) continue;
                    if(winding * cross(a, b, q) >= 0 && winding * cross(b, c, q) >= 0 &&
                       winding * cross(c, a, q) >= 0) {
                        contains_vertex = true;
                        break;
                    }
                }
                if(contains_vertex) continue;
                output[written++] = a;
                output[written++] = b;
                output[written++] = c;
            }
            for(int j = i + 1; j < length; ++j) remaining[j - 1] = remaining[j];
            --length;
            found = true;
            break;
        }
        if(!found) return 0;
    }
    return written;
}

bool apply_building_geometry_frame(bool rebind_lines = true) {
    if(ui.nav_building_point_count < 3 ||
       ui.nav_building_footprint_count == 0) return false;
    bool pixels_changed = false;
    std::size_t packed_index = 0;
    std::size_t triangle_offset = 0;
    for(std::uint8_t footprint_index = 0;
        footprint_index < ui.nav_building_footprint_count;
        ++footprint_index) {
        const moto_ui_building_span_t span =
            ui.nav_building_spans[footprint_index];
        for(std::uint8_t point_index = 0; point_index < span.point_count;
            ++point_index) {
            const std::size_t source = span.first_point_index + point_index;
            const auto [x, y] = map_point(ui.nav_building_x[source], ui.nav_building_y[source]);
            pixels_changed = pixels_changed ||
                ui.nav_building_points[packed_index].x != x ||
                ui.nav_building_points[packed_index].y != y;
            ui.nav_building_points[packed_index++] = {x, y};
        }
        // BLE omits the duplicate closing point; LVGL needs it explicitly.
        const auto closing =
            ui.nav_building_points[packed_index - span.point_count];
        pixels_changed = pixels_changed ||
            ui.nav_building_points[packed_index].x != closing.x ||
            ui.nav_building_points[packed_index].y != closing.y;
        ui.nav_building_points[packed_index] = closing;
        if(rebind_lines) {
            const auto *points = &ui.nav_building_points[packed_index - span.point_count];
            auto &outline = ui.nav_building_lines[footprint_index];
            auto *triangles = &ui.nav_building_triangles[triangle_offset];
            outline.triangles = triangles;
            outline.triangle_index_count = triangulate_footprint(points, span.point_count, triangles);
            triangle_offset += outline.triangle_index_count;
            outline.points = points;
            outline.count = static_cast<std::uint16_t>(span.point_count + 1U);
        }
        ++packed_index;
    }
    return pixels_changed || rebind_lines;
}

void apply_map_view() {
    const float zoom = ui.map_follow_scale * ui.map_overview_scale *
                       std::exp2(ui.map_zoom_step * 0.5F);
    const float angle = ui.map_angle * static_cast<float>(kPi / 1800.0);
    ui.map_cos = zoom * std::cos(angle);
    ui.map_sin = zoom * std::sin(angle);
    apply_building_geometry_frame(false);
    apply_road_geometry_frame(false);
    apply_route_geometry_frame(false);
    // Marker centre must land on the route's rider point. The presenter
    // (moto_nav_presenter.cpp kVehicleY) projects the rider to y = px(196) in
    // panel pixels, and map_point() rotates around that same anchor, so the
    // route's nearest-to-rider vertex renders at px(196) (+ pan + ahead). The
    // marker is px(29) tall, so its top-left is px(196) - px(14.5) = px(181.5).
    // Keep this in sync with kVehicleY if that anchor ever changes.
    lv_obj_set_pos(ui.nav_marker,
                   px(180) - lv_obj_get_width(ui.nav_marker) / 2 + ui.map_pan_x,
                   static_cast<int>(px(181.5)) + ui.map_pan_y + ui.map_ahead_y);
    lv_obj_set_style_transform_rotation(ui.nav_marker, ui.map_angle, 0);
    position_road_labels();
    lv_obj_invalidate(ui.nav_map);
}

void reset_map_view() {
    ui.map_pan_x = ui.map_pan_y = ui.map_angle = ui.map_zoom_step = 0;
    ui.map_overview = false;
    apply_map_view();
}

/// Zooms out to show the surrounding route network, or returns to the close
/// follow view. The state is independent of the manual pan/zoom gesture so it
/// is not cancelled by the idle reset.
void toggle_map_overview() {
    ui.map_overview = !ui.map_overview;
    ui.map_pan_x = ui.map_pan_y = ui.map_angle = ui.map_zoom_step = 0;
    apply_map_view();
}
void constrain_map_pan(float zoom) {
    // Leave room to request roads outside the current scene. The limit is a
    // geographic radius, so zooming in does not shrink the browsable area.
    const float ppm = ui.map_projection.pixels_per_meter > 0
                        ? ui.map_projection.pixels_per_meter : 0.57F;
    const float radius = 1200.0F * ppm * zoom;
    const float distance = std::hypot(static_cast<float>(ui.map_pan_x),
                                      static_cast<float>(ui.map_pan_y));
    if(distance > radius) {
        ui.map_pan_x = std::lround(ui.map_pan_x * radius / distance);
        ui.map_pan_y = std::lround(ui.map_pan_y * radius / distance);
    }
}

void change_map_transform(float steps, int rotation) {
    const float new_steps = std::clamp(ui.map_zoom_step + steps, -4.0F, 4.0F);
    const float ratio = std::exp2((new_steps - ui.map_zoom_step) * 0.5F);
    const float angle = rotation * static_cast<float>(kPi / 1800.0);
    const float c = ratio * std::cos(angle), s = ratio * std::sin(angle);
    const int x = ui.map_pan_x, y = ui.map_pan_y;
    ui.map_pan_x = std::lround(c * x - s * y);
    ui.map_pan_y = std::lround(s * x + c * y);
    ui.map_zoom_step = new_steps;
    ui.map_angle = (ui.map_angle + rotation) % 3600;
    constrain_map_pan(ui.map_follow_scale * std::exp2(new_steps * 0.5F));
    apply_map_view();
}

void map_tap(lv_point_t point) {
    if(ui.tap_pending && lv_tick_elaps(ui.last_tap_ms) <= 550 &&
              std::abs(point.x - ui.last_tap.x) <= px(52) &&
              std::abs(point.y - ui.last_tap.y) <= px(52)) {
        ui.tap_pending = false;
        // Double-tap swaps between the close follow view and route overview.
        toggle_map_overview();
        return;
    } else {
        ui.last_tap = point;
        ui.last_tap_ms = lv_tick_get();
        ui.tap_pending = true;
        return;
    }
}

// Two real fingers zoom the road network around the map centre. LVGL's own
// pinch recognizer is fed from the CST9217 multi-touch samples, so no extra
// pointer device or firmware-side touch polling is needed.
void map_gesture_event(lv_event_t *event) {
#if LV_USE_GESTURE_RECOGNITION
    if(lv_event_get_gesture_type(event) != LV_INDEV_GESTURE_PINCH) return;
    const auto state = lv_event_get_gesture_state(event, LV_INDEV_GESTURE_PINCH);
    if(state == LV_INDEV_GESTURE_STATE_RECOGNIZED) {
        const float scale = lv_event_get_pinch_scale(event);
        if(!(scale > 0)) return;
        if(!ui.pinching) {
            ui.pinching = true;
            ui.pinch_last_scale = 1;
            ui.map_owns_touch = false;
            ui.tap_pending = false;
        }
        const float ratio = scale / ui.pinch_last_scale;
        if(ratio > 0.02F && std::abs(ratio - 1.0F) > 0.005F) {
            ui.pinch_last_scale = scale;
            change_map_transform(std::log2(ratio) * 2.0F, 0);
        }
    } else if(state == LV_INDEV_GESTURE_STATE_ENDED ||
              state == LV_INDEV_GESTURE_STATE_CANCELED) {
        ui.pinching = false;
        ui.pinch_last_scale = 1;
    }
#endif
}

void map_touch_event(lv_event_t *event) {
    const auto code = lv_event_get_code(event);
    auto *indev = lv_indev_active();
    if(code == LV_EVENT_PRESS_LOST || !indev || ui.nav_route_point_count < 2) {
        ui.map_owns_touch = false;
        ui.tap_pending = false;
        if(code == LV_EVENT_PRESS_LOST) ui.pinching = false;
        return;
    }
    lv_point_t point;
    lv_indev_get_point(indev, &point);
    if(code == LV_EVENT_PRESSED) {
        // A fresh touch always starts a new gesture, even if a previous pinch
        // end event was lost with the second finger.
        ui.pinching = false;
        ui.pinch_last_scale = 1;
        ui.map_owns_touch = true;
        ui.touch_started_ms = ui.map_activity_ms = lv_tick_get();
        ui.map_gesture = MapGesture::Pending;
        ui.touch_left_tap_zone = false;
        ui.touch_start = ui.touch_last = point;
        return;
    }
    if(ui.pinching) {
        ui.map_owns_touch = false;
        return;
    }
    if(!ui.map_owns_touch) return;
    const bool released = code == LV_EVENT_RELEASED;
    const int dx = point.x - ui.touch_start.x, dy = point.y - ui.touch_start.y;
    const int ax = std::abs(dx), ay = std::abs(dy);
    const int delta_x = point.x - ui.touch_last.x, delta_y = point.y - ui.touch_last.y;
    const auto elapsed = lv_tick_elaps(ui.touch_started_ms);
    ui.map_activity_ms = lv_tick_get();
    if(ui.map_gesture == MapGesture::Pending) {
        // Defer a horizontal drag briefly so a glove swipe can commit the page
        // without first shifting the map. The lower HUD also accepts slow swipes.
        const bool horizontal = ax > ay * 1.4F;
        const bool page_swipe = horizontal && ax >= px(50) &&
                                (elapsed <= 300 || ui.touch_start.y >= px(280));
        if(page_swipe) {
            ui.map_owns_touch = ui.tap_pending = false;
            step_page(dx < 0, indev);
            return;
        }
        if(ax > px(9) || ay > px(9)) ui.touch_left_tap_zone = true;
        if(!ui.touch_left_tap_zone && elapsed >= 350 && ui.touch_start.y < px(280)) {
            ui.map_gesture = MapGesture::Hold;
            ui.tap_pending = false;
            ui.touch_last = point;
        } else if(ui.touch_left_tap_zone &&
                  (released || !horizontal || (elapsed > 300 && ui.touch_start.y < px(280)))) {
            ui.map_gesture = MapGesture::Pan;
            ui.tap_pending = false;
        }
    }
    if(ui.map_gesture == MapGesture::Hold && std::max(ax, ay) >= px(12))
        ui.map_gesture = ay >= ax ? MapGesture::Zoom : MapGesture::Rotate;

    if(ui.map_gesture == MapGesture::Pan) {
        if(delta_x || delta_y) {
            ui.map_pan_x += delta_x;
            ui.map_pan_y += delta_y;
            constrain_map_pan(ui.map_follow_scale * std::exp2(ui.map_zoom_step * 0.5F));
            apply_map_view();
        }
        ui.touch_last = point;
    } else if(ui.map_gesture == MapGesture::Zoom || ui.map_gesture == MapGesture::Rotate) {
        if(ui.map_gesture == MapGesture::Zoom && delta_y)
            change_map_transform(-static_cast<float>(delta_y) / px(50), 0);
        if(ui.map_gesture == MapGesture::Rotate && delta_x)
            change_map_transform(0, delta_x * 8);
        ui.touch_last = point;
    }
    if(released) {
        ui.map_owns_touch = false;
        if(!ui.touch_left_tap_zone && ui.map_gesture == MapGesture::Pending) map_tap(point);
    }
}

void install_map_touch(lv_obj_t *object) {
    lv_obj_add_flag(object, LV_OBJ_FLAG_PRESS_LOCK);
    for(auto code : {LV_EVENT_PRESSED, LV_EVENT_PRESSING, LV_EVENT_RELEASED, LV_EVENT_PRESS_LOST})
        lv_obj_add_event_cb(object, map_touch_event, code, nullptr);
    lv_obj_add_event_cb(object, map_gesture_event, LV_EVENT_GESTURE, nullptr);
}

bool manual_map_view() {
    return ui.map_pan_x || ui.map_pan_y || ui.map_angle || ui.map_zoom_step;
}

void update_phone_focus(bool browsing) {
    if(!ui.focus_callback || lv_tick_elaps(ui.focus_attempt_at) < 650) return;
    const auto& projection = ui.map_projection;
    const float norm = ui.map_cos * ui.map_cos + ui.map_sin * ui.map_sin;
    const float min_offset = 100.0F * projection.pixels_per_meter;
    const float offset2 = static_cast<float>(ui.map_pan_x) * ui.map_pan_x +
                          static_cast<float>(ui.map_pan_y) * ui.map_pan_y;
    if(!browsing || projection.pixels_per_meter <= 0 || offset2 < min_offset * min_offset * norm) {
        if(ui.phone_browsing) {
            ui.focus_attempt_at = lv_tick_get();
            if(ui.focus_callback(false, 0, 0, ui.focus_context)) ui.phone_browsing = false;
        }
        return;
    }
    std::int32_t latitude, longitude;
    if(!moto::ui::browse_point(projection, -ui.map_pan_x, -ui.map_pan_y,
                               ui.map_cos, ui.map_sin, latitude, longitude)) return;
    const float dx = (static_cast<double>(longitude) - ui.last_focus_longitude) *
                     projection.cos_latitude * 0.111195;
    const float dy = (static_cast<double>(latitude) - ui.last_focus_latitude) * 0.111195;
    if(ui.phone_browsing && dx * dx + dy * dy < 80.0F * 80.0F) return;
    ui.focus_attempt_at = lv_tick_get();
    if(ui.focus_callback(true, latitude, longitude, ui.focus_context)) {
        ui.phone_browsing = true;
        ui.last_focus_latitude = latitude;
        ui.last_focus_longitude = longitude;
    }
}

void update_follow_camera() {
    if(ui.page != MOTO_UI_PAGE_NAVIGATION) return;
    const bool guiding = ui.nav_route_point_count >= 2;
    // Ease the overview zoom so a double-tap reads as a smooth map gesture.
    const float overview_target = ui.map_overview ? 0.45F : 1.0F;
    const float overview_delta = overview_target - ui.map_overview_scale;
    if(std::abs(overview_delta) > 0.002F) {
        if(ui.reduce_motion) ui.map_overview_scale = overview_target;
        else ui.map_overview_scale += overview_delta * 0.18F;
        apply_map_view();
    } else if(ui.map_overview_scale != overview_target) {
        ui.map_overview_scale = overview_target;
        apply_map_view();
    }
    if(manual_map_view() && (!guiding ||
       (!ui.map_owns_touch && lv_tick_elaps(ui.map_activity_ms) >= (ui.moving_fix ? 2500U : 8000U))))
        reset_map_view();
    update_phone_focus(guiding && manual_map_view());
    if(!guiding || manual_map_view() || ui.map_owns_touch) return;
    const int target_y = std::lround(MOTO_UI_CANVAS_HEIGHT * ui.follow_target.ahead);
    const float delta = ui.follow_target.scale - ui.map_follow_scale;
    if(std::abs(delta) < 0.001F && target_y == ui.map_ahead_y) return;
    if(ui.reduce_motion || std::abs(delta) < 0.01F) ui.map_follow_scale = ui.follow_target.scale;
    else ui.map_follow_scale += delta * 0.15F;
    if(ui.reduce_motion) ui.map_ahead_y = target_y;
    else ui.map_ahead_y += std::clamp(target_y - ui.map_ahead_y, -2, 2);
    apply_map_view();
}

void route_motion_tick(lv_timer_t *) {
#ifdef MOTO_UI_BENCH_FREEZE
    return;
#endif
    update_follow_camera();
    if(ui.nav_route_target_count < 2 || ui.nav_route_point_count < 2) return;
    // 0.39 at 25 ms has approximately the same smoothing time constant as
    // the old 0.56 at 40 ms, but supplies smaller and more frequent steps.
    // Screen coordinates need subpixel precision, not geographic doubles.
    // Float uses the ESP32-S3 FPU for every point in this 40 Hz hot loop.
    const float blend = ui.reduce_motion ? 1.0F : 0.39F;
    bool route_moved = false;
    for(std::uint8_t i = 0; i < ui.nav_route_point_count; ++i) {
        const float dx = ui.nav_route_target_x[i] - ui.nav_route_x[i];
        const float dy = ui.nav_route_target_y[i] - ui.nav_route_y[i];
        if(std::abs(dx) < 0.08F && std::abs(dy) < 0.08F) {
            ui.nav_route_x[i] = ui.nav_route_target_x[i];
            ui.nav_route_y[i] = ui.nav_route_target_y[i];
            continue;
        }
        ui.nav_route_x[i] += dx * blend;
        ui.nav_route_y[i] += dy * blend;
        route_moved = true;
    }
    bool roads_moved = false;
    for(std::uint8_t i = 0; i < ui.nav_road_point_count; ++i) {
        const float dx = ui.nav_road_target_x[i] - ui.nav_road_x[i];
        const float dy = ui.nav_road_target_y[i] - ui.nav_road_y[i];
        if(std::abs(dx) < 0.08F && std::abs(dy) < 0.08F) {
            ui.nav_road_x[i] = ui.nav_road_target_x[i];
            ui.nav_road_y[i] = ui.nav_road_target_y[i];
            continue;
        }
        ui.nav_road_x[i] += dx * blend;
        ui.nav_road_y[i] += dy * blend;
        roads_moved = true;
    }
    bool buildings_moved = false;
    for(std::uint8_t i = 0; i < ui.nav_building_point_count; ++i) {
        const float dx = ui.nav_building_target_x[i] - ui.nav_building_x[i];
        const float dy = ui.nav_building_target_y[i] - ui.nav_building_y[i];
        if(std::abs(dx) < 0.08F && std::abs(dy) < 0.08F) {
            ui.nav_building_x[i] = ui.nav_building_target_x[i];
            ui.nav_building_y[i] = ui.nav_building_target_y[i];
            continue;
        }
        ui.nav_building_x[i] += dx * blend;
        ui.nav_building_y[i] += dy * blend;
        buildings_moved = true;
    }
    // The line objects retain pointers to the mutable point arrays. Ordinary
    // animation therefore only changes those arrays and invalidates the one
    // common map layer. Rebinding every road/building used to invalidate the
    // same 466x232 region dozens of times per frame.
    bool pixels_changed = false;
    if(buildings_moved) {
        pixels_changed = apply_building_geometry_frame(false) || pixels_changed;
    }
    if(roads_moved) {
        pixels_changed = apply_road_geometry_frame(false) || pixels_changed;
    }
    if(route_moved) {
        pixels_changed = apply_route_geometry_frame(false) || pixels_changed;
    }
    if(pixels_changed) lv_obj_invalidate(ui.nav_map);
}

void update_road_geometry(const moto_ui_state_t *state) {
    const std::uint8_t point_count = std::min<std::uint8_t>(
        state->road_point_count, MOTO_UI_ROAD_POINT_CAPACITY);
    const std::uint8_t polyline_count = std::min<std::uint8_t>(
        state->road_polyline_count, MOTO_UI_ROAD_POLYLINE_CAPACITY);
    if(point_count < 2 || polyline_count == 0) {
        ui.nav_road_point_count = 0;
        ui.nav_road_polyline_count = 0;
        ui.nav_road_scene_revision = state->map_scene_revision;
        rebuild_road_labels();
        lv_obj_invalidate(ui.nav_map_surface);
        return;
    }

    bool spans_changed =
        ui.nav_road_scene_revision != state->map_scene_revision ||
        ui.nav_road_point_count != point_count ||
        ui.nav_road_polyline_count != polyline_count;
    for(std::uint8_t i = 0; i < point_count; ++i) {
        ui.nav_road_target_x[i] = state->road_points[i].x;
        ui.nav_road_target_y[i] = state->road_points[i].y;
    }
    for(std::uint8_t i = 0; i < polyline_count; ++i) {
        const moto_ui_polyline_span_t next = state->road_polylines[i];
        spans_changed = spans_changed ||
                        ui.nav_road_spans[i].first_point_index !=
                            next.first_point_index ||
                        ui.nav_road_spans[i].point_count != next.point_count ||
                        ui.nav_road_spans[i].road_class != next.road_class;
        ui.nav_road_spans[i] = next;
    }

    // A wide point can move more than 96 px during a perfectly ordinary fast
    // yaw. Treating screen-space distance as a route replacement made the
    // whole map jump. Only topology/revision changes snap; motion interpolates.
    const bool snap = spans_changed || ui.reduce_motion;
    ui.nav_road_point_count = point_count;
    ui.nav_road_polyline_count = polyline_count;
    ui.nav_road_scene_revision = state->map_scene_revision;
    if(snap) {
        for(std::uint8_t i = 0; i < point_count; ++i) {
            ui.nav_road_x[i] = ui.nav_road_target_x[i];
            ui.nav_road_y[i] = ui.nav_road_target_y[i];
        }
    }
    if(spans_changed) {
        rebuild_road_labels();
    }
    if(snap) apply_road_geometry_frame();
    position_road_labels();
}


void update_building_geometry(const moto_ui_state_t *state) {
    const std::uint8_t point_count = std::min<std::uint8_t>(
        state->building_point_count, MOTO_UI_BUILDING_POINT_CAPACITY);
    const std::uint8_t footprint_count = std::min<std::uint8_t>(
        state->building_footprint_count,
        MOTO_UI_BUILDING_FOOTPRINT_CAPACITY);
    if(point_count < 3 || footprint_count == 0) {
        ui.nav_building_point_count = 0;
        ui.nav_building_footprint_count = 0;
        ui.nav_building_scene_revision = state->map_scene_revision;
        lv_obj_invalidate(ui.nav_map_surface);
        return;
    }

    bool spans_changed =
        ui.nav_building_scene_revision != state->map_scene_revision ||
        ui.nav_building_point_count != point_count ||
        ui.nav_building_footprint_count != footprint_count;
    for(std::uint8_t i = 0; i < point_count; ++i) {
        ui.nav_building_target_x[i] = state->building_points[i].x;
        ui.nav_building_target_y[i] = state->building_points[i].y;
    }
    for(std::uint8_t i = 0; i < footprint_count; ++i) {
        const moto_ui_building_span_t next = state->building_footprints[i];
        spans_changed = spans_changed ||
                        ui.nav_building_spans[i].first_point_index !=
                            next.first_point_index ||
                        ui.nav_building_spans[i].point_count !=
                            next.point_count ||
                        ui.nav_building_spans[i].building_class !=
                            next.building_class;
        ui.nav_building_spans[i] = next;
    }

    const bool snap = spans_changed || ui.reduce_motion;
    ui.nav_building_point_count = point_count;
    ui.nav_building_footprint_count = footprint_count;
    ui.nav_building_scene_revision = state->map_scene_revision;
    if(snap) {
        for(std::uint8_t i = 0; i < point_count; ++i) {
            ui.nav_building_x[i] = ui.nav_building_target_x[i];
            ui.nav_building_y[i] = ui.nav_building_target_y[i];
        }
    }
    if(spans_changed) {
        // The footprint fill colour follows the active palette through
        // nav_map_land; the single surface reads it at draw time.
        lv_obj_invalidate(ui.nav_map_surface);
    }
    if(snap) apply_building_geometry_frame();
}

void update_route_geometry(const moto_ui_state_t *state) {
    ui.map_projection = state->map_projection;
    const std::uint8_t count = std::min<std::uint8_t>(
        state->route_point_count, MOTO_UI_ROUTE_POINT_CAPACITY);
    if((count < 2 || state->route_identity != ui.nav_route_identity) &&
       (ui.map_pan_x || ui.map_pan_y || ui.map_angle || ui.map_zoom_step))
        reset_map_view();
    if(count < 2) {
        ui.nav_route_point_count = 0;
        ui.nav_route_target_count = 0;
        ui.nav_route_identity = state->route_identity;
        ui.nav_route_generation = state->route_generation;
        lv_obj_add_flag(ui.nav_marker, LV_OBJ_FLAG_HIDDEN);
        lv_obj_invalidate(ui.nav_map_surface);
        return;
    }

    for(std::uint8_t i = 0; i < count; ++i) {
        ui.nav_route_target_x[i] = state->route_points[i].x;
        ui.nav_route_target_y[i] = state->route_points[i].y;
    }

    // A new route or a wholesale reroute should appear immediately. Ordinary
    // GNSS/IMU updates are blended at 40 Hz so the road glides under the fixed
    // rider marker instead of jumping from one phone fix to the next.
    const bool snap = ui.nav_route_identity != state->route_identity ||
                      ui.nav_route_generation != state->route_generation ||
                      ui.nav_route_point_count != count || ui.reduce_motion;
    ui.nav_route_target_count = count;
    ui.nav_route_point_count = count;
    ui.nav_route_identity = state->route_identity;
    ui.nav_route_generation = state->route_generation;
    if(snap) {
        for(std::uint8_t i = 0; i < count; ++i) {
            ui.nav_route_x[i] = ui.nav_route_target_x[i];
            ui.nav_route_y[i] = ui.nav_route_target_y[i];
        }
    }

    lv_obj_remove_flag(ui.nav_marker, LV_OBJ_FLAG_HIDDEN);
    if(snap) apply_route_geometry_frame();
}

// Maneuver glyphs are authored in design units. One factor scales every
// coordinate and stroke so the whole prompt can grow uniformly. The hero
// glyph sits at design (59, 60) and uses 0.95x of the 110-unit geometry.
constexpr double kManeuverScale = 1.0;
constexpr int mg(double value) {
    return nd(static_cast<int>(value * kManeuverScale + 0.5));
}

lv_point_precise_t arrow_base(const lv_point_precise_t& previous,
                              const lv_point_precise_t& tip,
                              double head_length = mg(20.0)) {
    const double dx = static_cast<double>(tip.x - previous.x);
    const double dy = static_cast<double>(tip.y - previous.y);
    const double length = std::max(1.0, std::hypot(dx, dy));
    const double ux = dx / length;
    const double uy = dy / length;
    return {
        static_cast<lv_value_precise_t>(tip.x - ux * head_length),
        static_cast<lv_value_precise_t>(tip.y - uy * head_length),
    };
}

// Chevron head: two round-capped strokes meeting at the tip. The reference
// art uses an open, rounded head instead of a filled triangle, so the whole
// arrow keeps a soft silhouette with no sharp angles.
void draw_round_polyline(lv_layer_t *layer, lv_color_t color, lv_opa_t opa,
                         int width, const lv_point_precise_t *points,
                         int count);

void draw_arrowhead(lv_layer_t *layer, const lv_area_t& area,
                    const lv_point_precise_t& previous,
                    const lv_point_precise_t& tip, int width,
                    lv_color_t color, lv_opa_t opa = LV_OPA_COVER) {
    const double dx = static_cast<double>(tip.x - previous.x);
    const double dy = static_cast<double>(tip.y - previous.y);
    const double length = std::max(1.0, std::hypot(dx, dy));
    const double ux = dx / length;
    const double uy = dy / length;
    const auto base = arrow_base(previous, tip);
    const double wing = mg(18.0);
    const lv_point_precise_t wings[2] = {
        {static_cast<lv_value_precise_t>(base.x - uy * wing),
         static_cast<lv_value_precise_t>(base.y + ux * wing)},
        {static_cast<lv_value_precise_t>(base.x + uy * wing),
         static_cast<lv_value_precise_t>(base.y - ux * wing)},
    };
    // One three-point polyline (wing -> tip -> wing) lets the renderer round
    // the chevron's vertex the way the phone's StrokeStyle(lineJoin: .round)
    // does; two independent segments left a visible notch that read as a
    // deformed head.
    const lv_point_precise_t head_points[3] = {
        {static_cast<lv_value_precise_t>(area.x1 + wings[0].x),
         static_cast<lv_value_precise_t>(area.y1 + wings[0].y)},
        {static_cast<lv_value_precise_t>(area.x1 + tip.x),
         static_cast<lv_value_precise_t>(area.y1 + tip.y)},
        {static_cast<lv_value_precise_t>(area.x1 + wings[1].x),
         static_cast<lv_value_precise_t>(area.y1 + wings[1].y)},
    };
    draw_round_polyline(layer, color, opa, width, head_points, 3);
}

// Paints the maneuver glyph once. `grow` widens every stroke and expands the
// filled shapes so the same geometry can also be drawn as a soft shadow, and
// `opa` fades the whole glyph.

// LVGL only rounds the two ends of a multi-point line, so interior corners
// show miter notches. Stroking each segment with round caps reproduces the
// phone's lineJoin: .round and keeps the arrow solid at every bend.
void draw_round_polyline(lv_layer_t *layer, lv_color_t color, lv_opa_t opa,
                         int width, const lv_point_precise_t *points,
                         int count) {
    for(int i = 0; i + 1 < count; ++i) {
        lv_draw_line_dsc_t line;
        lv_draw_line_dsc_init(&line);
        line.color = color;
        line.opa = opa;
        line.width = width;
        line.round_start = 1;
        line.round_end = 1;
        line.p1 = points[i];
        line.p2 = points[i + 1];
        lv_draw_line(layer, &line);
    }
}

void draw_maneuver_glyph(lv_layer_t *layer, const lv_area_t& area,
                         lv_color_t color, int grow,
                         lv_opa_t opa = LV_OPA_COVER) {
    const int stroke = grow * 2;
    lv_point_precise_t points[8]{};
    int count = 0;
    switch(ui.nav_maneuver_type) {
        // Quarter-circle elbow: the bend is drawn as an arc instead of two
        // segments meeting at a corner, matching the reference's large,
        // softly rounded turn.
        case MOTO_MANEUVER_RIGHT:
        case MOTO_MANEUVER_LEFT: {
            const bool right = ui.nav_maneuver_type == MOTO_MANEUVER_RIGHT;
            const int width = mg(8.4) + stroke;
            constexpr double r = 15.0;
            const double stem_x = right ? 34.0 : 82.0;
            // Horizontal reach trimmed by one third versus the previous art.
            const double tip_x = right ? 81.3 : 34.7;
            const double center_x = right ? stem_x + r : stem_x - r;
            const double center_y = 42.0 + r;

            // Stem, quarter-circle elbow and arm are one polyline. Drawing the
            // elbow as a separate lv_draw_arc left a visible seam where the
            // arc ends met the straight strokes. Sampling the same quarter
            // circle into the shaft guarantees the corner is continuous.
            constexpr int kElbowSteps = 10;
            lv_point_precise_t path[kElbowSteps + 4]{};
            int path_count = 0;
            path[path_count++] = {
                static_cast<lv_value_precise_t>(area.x1 + mg(stem_x)),
                static_cast<lv_value_precise_t>(area.y1 + mg(80))};
            path[path_count++] = {
                static_cast<lv_value_precise_t>(area.x1 + mg(stem_x)),
                static_cast<lv_value_precise_t>(area.y1 + mg(center_y))};
            for(int step = 1; step <= kElbowSteps; ++step) {
                const double t = static_cast<double>(step) / kElbowSteps;
                const double angle_deg =
                    right ? 180.0 + 90.0 * t : 360.0 - 90.0 * t;
                const double radians = angle_deg * kPi / 180.0;
                path[path_count++] = {
                    static_cast<lv_value_precise_t>(
                        area.x1 + mg(center_x + std::cos(radians) * r)),
                    static_cast<lv_value_precise_t>(
                        area.y1 + mg(center_y + std::sin(radians) * r))};
            }
            // Run the shaft all the way into the tip so no gap is visible
            // between the horizontal bar and the chevron head.
            path[path_count++] = {
                static_cast<lv_value_precise_t>(area.x1 + mg(tip_x)),
                static_cast<lv_value_precise_t>(area.y1 + mg(42))};

            const lv_point_precise_t previous = {
                static_cast<lv_value_precise_t>(mg(center_x)),
                static_cast<lv_value_precise_t>(mg(42))};
            const lv_point_precise_t tip = {
                static_cast<lv_value_precise_t>(mg(tip_x)),
                static_cast<lv_value_precise_t>(mg(42))};
            draw_arrowhead(layer, area, previous, tip, width, color, opa);
            draw_round_polyline(layer, color, opa, width, path, path_count);
            return;
        }
        case MOTO_MANEUVER_SLIGHT_RIGHT:
            points[0] = {mg(36), mg(90)};
            points[1] = {mg(36), mg(72)};
            points[2] = {mg(96), mg(12)};
            count = 3;
            break;
        case MOTO_MANEUVER_SLIGHT_LEFT:
            points[0] = {mg(80), mg(90)};
            points[1] = {mg(80), mg(72)};
            points[2] = {mg(20), mg(12)};
            count = 3;
            break;
        case MOTO_MANEUVER_UTURN:
            points[0] = {mg(88), mg(102)};
            points[1] = {mg(88), mg(50)};
            points[2] = {mg(82), mg(33)};
            points[3] = {mg(69), mg(23)};
            points[4] = {mg(51), mg(20)};
            points[5] = {mg(34), mg(27)};
            points[6] = {mg(25), mg(43)};
            points[7] = {mg(25), mg(84)};
            count = 8;
            break;
        case MOTO_MANEUVER_ROUNDABOUT: {
            lv_draw_line_dsc_t stem;
            lv_draw_line_dsc_init(&stem);
            stem.color = color;
            stem.opa = opa;
            stem.width = mg(11) + stroke;
            stem.round_start = 1;
            stem.round_end = 1;
            stem.p1 = {static_cast<lv_value_precise_t>(area.x1 + mg(58)),
                       static_cast<lv_value_precise_t>(area.y1 + mg(101))};
            stem.p2 = {static_cast<lv_value_precise_t>(area.x1 + mg(58)),
                       static_cast<lv_value_precise_t>(area.y1 + mg(79))};
            lv_draw_line(layer, &stem);

            lv_draw_arc_dsc_t circle;
            lv_draw_arc_dsc_init(&circle);
            circle.color = color;
            circle.opa = opa;
            circle.width = mg(11) + stroke;
            circle.rounded = 1;
            circle.center = {
                static_cast<int32_t>(area.x1 + mg(58)),
                static_cast<int32_t>(area.y1 + mg(53)),
            };
            circle.radius = mg(27);
            circle.start_angle = 86;
            circle.end_angle = 326;
            lv_draw_arc(layer, &circle);

            const lv_point_precise_t previous = {mg(69), mg(24)};
            const lv_point_precise_t tip = {mg(86), mg(36)};
            draw_arrowhead(layer, area, previous, tip, mg(11) + stroke,
                           color, opa);
            return;
        }
        case MOTO_MANEUVER_ARRIVE: {
            lv_draw_line_dsc_t pole;
            lv_draw_line_dsc_init(&pole);
            pole.color = color;
            pole.opa = opa;
            pole.width = mg(8.0) + stroke;
            pole.round_start = 1;
            pole.round_end = 1;
            pole.p1 = {static_cast<lv_value_precise_t>(area.x1 + mg(58)),
                       static_cast<lv_value_precise_t>(area.y1 + mg(70))};
            pole.p2 = {static_cast<lv_value_precise_t>(area.x1 + mg(58)),
                       static_cast<lv_value_precise_t>(area.y1 + mg(41))};
            lv_draw_line(layer, &pole);

            // Checkered finish flag: a 4×3 grid with alternating squares,
            // which reads clearly at navigation size and no longer looks like
            // a plain pennant.
            lv_draw_rect_dsc_t square;
            lv_draw_rect_dsc_init(&square);
            square.bg_color = color;
            square.bg_opa = opa;
            square.radius = 0;
            square.border_opa = LV_OPA_TRANSP;
            for(int row = 0; row < 3; ++row) {
                for(int col = 0; col < 4; ++col) {
                    if(((row + col) & 1) != 0) continue;
                    const lv_area_t cell{
                        static_cast<int32_t>(area.x1 + mg(60 + col * 7)),
                        static_cast<int32_t>(area.y1 + mg(41 + row * 7)),
                        static_cast<int32_t>(area.x1 + mg(66 + col * 7)),
                        static_cast<int32_t>(area.y1 + mg(47 + row * 7)),
                    };
                    lv_draw_rect(layer, &square, &cell);
                }
            }
            return;
        }
        case MOTO_MANEUVER_STRAIGHT:
        default:
            points[0] = {mg(58), mg(58)};
            points[1] = {mg(58), mg(5)};
            count = 2;
            break;
    }

    lv_point_precise_t absolute[8]{};
    for(int i = 0; i < count; ++i) {
        // Keep the shaft running to the tip; the chevron only adds the wings,
        // so the head is filled instead of showing a gap.
        absolute[i] = {
            static_cast<lv_value_precise_t>(area.x1 + points[i].x),
            static_cast<lv_value_precise_t>(area.y1 + points[i].y),
        };
    }
    // The chevron head is painted first so the shaft's round cap covers the
    // join and the stroke never shows an anti-aliased seam inside its tip.
    draw_arrowhead(layer, area, points[count - 2], points[count - 1],
                   mg(8.4) + stroke, color, opa);
    draw_round_polyline(layer, color, opa, mg(8.4) + stroke, absolute, count);
}

void draw_design_lane(lv_layer_t *layer, int center_x, int base_y, int height,
                      moto_lane_turn_t turn, lv_color_t color, int width);

void draw_maneuver_icon(lv_event_t *event) {
    PROF_T0();
    lv_layer_t *layer = lv_event_get_layer(event);
    const NavLayoutSpec spec = navigation_layout();
    const int theme = nav_style_effective >> 2;

    if(ui.nav_maneuver_type == MOTO_MANEUVER_STRAIGHT) {
        const lv_point_precise_t head[3] = {
            {np(spec.arrow_tip_x - spec.arrow_wing_x),
             np(spec.arrow_tip_y + spec.arrow_wing_y)},
            {np(spec.arrow_tip_x), np(spec.arrow_tip_y)},
            {np(spec.arrow_tip_x + spec.arrow_wing_x),
             np(spec.arrow_tip_y + spec.arrow_wing_y)},
        };
        const lv_point_precise_t shaft[2] = {
            {np(spec.arrow_tip_x), np(spec.arrow_tip_y)},
            {np(spec.arrow_tip_x), np(spec.arrow_shaft_y)},
        };
        if(theme != 1) {
            draw_round_polyline(layer, nav_palette.route, 42, 18, head, 3);
            draw_round_polyline(layer, nav_palette.route, 42, 18, shaft, 2);
        }
        draw_round_polyline(layer, nav_palette.route, LV_OPA_COVER, 10, head, 3);
        draw_round_polyline(layer, nav_palette.route, LV_OPA_COVER, 10, shaft, 2);
    } else {
        moto_lane_turn_t turn = MOTO_UI_LANE_UNKNOWN;
        switch(ui.nav_maneuver_type) {
            case MOTO_MANEUVER_LEFT: turn = MOTO_UI_LANE_LEFT; break;
            case MOTO_MANEUVER_RIGHT: turn = MOTO_UI_LANE_RIGHT; break;
            case MOTO_MANEUVER_SLIGHT_LEFT: turn = MOTO_UI_LANE_SLIGHT_LEFT; break;
            case MOTO_MANEUVER_SLIGHT_RIGHT: turn = MOTO_UI_LANE_SLIGHT_RIGHT; break;
            case MOTO_MANEUVER_UTURN: turn = MOTO_UI_LANE_UTURN; break;
            default: break;
        }
        if(turn != MOTO_UI_LANE_UNKNOWN) {
            draw_design_lane(layer,spec.arrow_tip_x,spec.arrow_shaft_y,
                             spec.arrow_shaft_y - spec.arrow_tip_y,turn,
                             nav_palette.route,10);
        } else {
            const lv_area_t glyph_area{
                nd(spec.arrow_tip_x - mg(58)), nd(spec.arrow_tip_y - mg(5)),
                nd(spec.arrow_tip_x + mg(58)), nd(spec.arrow_tip_y + mg(105))};
            if(theme != 1) {
                draw_maneuver_glyph(layer, glyph_area, nav_palette.route, 3, 42);
            }
            draw_maneuver_glyph(layer, glyph_area, nav_palette.route, 0);
        }
    }
    PROF_ADD(1);
}

void update_maneuver(moto_maneuver_t maneuver) {
    if(ui.nav_maneuver_type == maneuver) return;
    ui.nav_maneuver_type = maneuver;
    lv_obj_invalidate(ui.nav_maneuver);
}

void draw_segment(lv_layer_t *layer, lv_color_t color, int width,
                  lv_opa_t opacity, const lv_point_precise_t *points,
                  int count) {
    lv_draw_line_dsc_t line;
    lv_draw_line_dsc_init(&line);
    line.color = color;
    line.width = width;
    line.opa = opacity;
    line.round_start = 1;
    line.round_end = 1;
    // LVGL's descriptor predates const-correct polyline inputs; the draw task
    // only reads the points for the duration of this call.
    line.points = const_cast<lv_point_precise_t *>(points);
    line.point_cnt = count;
    lv_draw_line(layer, &line);
}

void draw_disc(lv_layer_t *layer, int x, int y, int diameter,
               lv_color_t color, lv_opa_t opacity) {
    lv_draw_rect_dsc_t disc;
    lv_draw_rect_dsc_init(&disc);
    disc.radius = LV_RADIUS_CIRCLE;
    disc.bg_color = color;
    disc.bg_opa = opacity;
    disc.border_opa = LV_OPA_TRANSP;
    const lv_area_t area = {
        x - diameter / 2,
        y - diameter / 2,
        x + diameter / 2,
        y + diameter / 2,
    };
    lv_draw_rect(layer, &disc, &area);
}

void design_panel(lv_layer_t *layer, int x, int y, int width, int height,
                  int radius, lv_color_t fill, lv_opa_t fill_opa,
                  lv_color_t border, lv_opa_t border_opa, int border_width = 1) {
    lv_draw_rect_dsc_t panel;
    lv_draw_rect_dsc_init(&panel);
    panel.radius = nd(radius);
    panel.bg_color = fill;
    panel.bg_opa = fill_opa;
    panel.border_color = border;
    panel.border_opa = border_opa;
    panel.border_width = nd(border_width);
    const lv_area_t area{nd(x), nd(y), nd(x + width - 1), nd(y + height - 1)};
    lv_draw_rect(layer, &panel, &area);
}

void design_rule(lv_layer_t *layer, int x0, int y0, int x1, int y1,
                 lv_color_t color, lv_opa_t opa, int width = 1) {
    const lv_point_precise_t points[2] = {{np(x0), np(y0)}, {np(x1), np(y1)}};
    draw_segment(layer, color, nd(width), opa, points, 2);
}

void draw_navigation_chrome(lv_event_t *event) {
    lv_layer_t *layer = lv_event_get_layer(event);
    const NavLayoutSpec spec = navigation_layout();
    const int theme = nav_style_effective >> 2;
    const int layout = nav_style_effective & 3;
    const bool light = theme == 1;
    const bool neon = theme == 3;
    const lv_color_t panel = light ? lv_color_white()
                                   : neon ? nav_palette.route : lv_color_white();
    const lv_color_t border = light ? lv_color_make(0xE3, 0xE9, 0xF1)
                                    : neon ? nav_palette.route : lv_color_white();
    const lv_opa_t soft = light ? 242 : neon ? 23 : 13;
    const lv_opa_t strong = light ? 245 : neon ? 56 : 15;
    const lv_opa_t soft_border = light ? 255 : neon ? 56 : 18;
    const lv_opa_t strong_border = light ? 255 : neon ? 61 : 20;
    const auto capsule = [&](int x, int y, int w, int h, int r, bool prominent = false) {
        design_panel(layer, x, y, w, h, r, panel, prominent ? strong : soft,
                     border, prominent ? strong_border : soft_border);
    };
    // The chrome-drawn chip under the traffic light must vanish together with
    // the light: it used to stay behind after the signal ring was hidden.
    const bool has_signal = ui.nav_signal != MOTO_UI_SIGNAL_UNKNOWN;

    // Every compass uses the reference's 26 px circle. The N glyph is a label
    // above this static layer and is recoloured with the theme.
    capsule(spec.compass_x - 13, spec.compass_y - 13, 26, 26, 13);

    switch(layout) {
        case 0: {
            capsule(148,74,170,56,20);
            capsule(172,146,122,32,16,true);
            if(has_signal) capsule(148,196,118,40,20,true);
            const lv_color_t clock = neon ? lv_color_make(0xFF, 0xD2, 0x3F)
                : light ? lv_color_make(0x6E, 0x7A, 0x8B)
                        : lv_color_make(0x8B, 0x97, 0xA6);
            lv_draw_arc_dsc_t ring;
            lv_draw_arc_dsc_init(&ring);
            ring.color = clock;
            ring.opa = LV_OPA_COVER;
            ring.width = 2;
            ring.center = {191,162};
            ring.radius = 7;
            ring.start_angle = 0;
            ring.end_angle = 360;
            lv_draw_arc(layer, &ring);
            design_rule(layer,191,157,191,162,clock,LV_OPA_COVER,2);
            design_rule(layer,191,162,194,164,clock,LV_OPA_COVER,2);
            break;
        }
        case 1: {
            capsule(140,50,186,68,24,true);
            if(has_signal) capsule(64,180,120,44,22,true);
            const lv_color_t bottom = light ? lv_color_white()
                : neon ? lv_color_make(0x14, 0x07, 0x1E)
                       : lv_color_make(0x0A, 0x10, 0x16);
            design_panel(layer,86,264,294,128,28,bottom,235,border,
                         light ? 255 : neon ? 61 : 20);
            const lv_opa_t rule_opa = light ? 255 : neon ? 31 : 18;
            const lv_color_t rule = light ? lv_color_make(0xE8, 0xED, 0xF3) : border;
            design_rule(layer,108,316,358,316,rule,rule_opa);
            design_rule(layer,187,326,187,382,rule,rule_opa);
            design_rule(layer,288,326,288,382,rule,rule_opa);
            break;
        }
        case 2: {
            const lv_color_t tick = light ? lv_color_make(0xC7, 0xD2, 0xDE)
                : neon ? lv_color_make(0x33, 0x20, 0x4A)
                       : lv_color_make(0x1C, 0x2A, 0x38);
            for(int i = 0; i < 24; ++i) {
                const double angle = i * 15.0 * kPi / 180.0;
                const int x0 = std::lround(233 + std::sin(angle) * 217);
                const int y0 = std::lround(233 - std::cos(angle) * 217);
                const int x1 = std::lround(233 + std::sin(angle) * 220);
                const int y1 = std::lround(233 - std::cos(angle) * 220);
                design_rule(layer,x0,y0,x1,y1,tick,LV_OPA_COVER,3);
            }
            lv_draw_arc_dsc_t arc;
            lv_draw_arc_dsc_init(&arc);
            arc.color = nav_palette.route;
            arc.opa = light ? 179 : 140;
            arc.width = 3;
            arc.rounded = 1;
            arc.center = {233,233};
            arc.radius = 220;
            arc.start_angle = 231;
            arc.end_angle = 309;
            lv_draw_arc(layer, &arc);
            capsule(308,140,90,52,16,true);
            if(has_signal) capsule(52,292,118,40,20,true);
            break;
        }
        case 3: {
            capsule(128,62,210,48,24);
            if(has_signal) capsule(340,168,110,40,20);
            design_panel(layer,137,130,192,192,96,nav_palette.map_background,
                         LV_OPA_TRANSP,border,light ? 255 : neon ? 61 : 20,2);
            const lv_color_t rule = light ? lv_color_make(0xE6, 0xEB, 0xF2) : border;
            const lv_opa_t rule_opa = light ? 255 : neon ? 31 : 18;
            design_rule(layer,180,330,180,392,rule,rule_opa);
            design_rule(layer,286,330,286,392,rule,rule_opa);
            break;
        }
    }
}

void draw_signal_panel(lv_event_t *event) {
    lv_layer_t *layer = lv_event_get_layer(event);
    const NavLayoutSpec spec = navigation_layout();
    const int layout = nav_style_effective & 3;
    const bool light = (nav_style_effective >> 2) == 1;
    const int first = layout == 1 ? 24 : layout == 2 ? 22 : 20;
    const int step = layout == 1 ? 16 : 15;
    const int radius = layout == 1 ? 6 : 5;
    const int cy = spec.signal_y + spec.signal_h / 2;
    for(int lamp = 0; lamp < 3; ++lamp) {
        const bool active = (lamp == 0 && ui.nav_signal == MOTO_UI_SIGNAL_RED) ||
            (lamp == 1 && ui.nav_signal == MOTO_UI_SIGNAL_YELLOW) ||
            (lamp == 2 && ui.nav_signal == MOTO_UI_SIGNAL_GREEN);
        lv_color_t color;
        if(light && !active) {
            color = LV_COLOR_MAKE(0xD5, 0xDC, 0xE5);
        } else if(lamp == 0) {
            color = active ? (light ? lv_color_make(0xE0, 0x31, 0x31)
                                    : lv_color_make(0xFF, 0x45, 0x3A))
                           : lv_color_make(0x4A, 0x26, 0x27);
        } else if(lamp == 1) {
            color = active ? lv_color_make(0xFF, 0xD2, 0x3F)
                           : lv_color_make(0x5C, 0x4A, 0x21);
        } else {
            color = active ? lv_color_make(0x2F, 0xE3, 0xA0)
                           : lv_color_make(0x1E, 0x3A, 0x2E);
        }
        draw_disc(layer, spec.signal_x + first + lamp * step, cy,
                  radius * 2, color, LV_OPA_COVER);
    }
}

struct LaneArrowPoint {
    float x;
    float y;
};

void draw_pixel_grid(lv_event_t *event) {
    lv_obj_t *object = lv_event_get_target_obj(event);
    lv_area_t area;
    lv_obj_get_coords(object, &area);
    lv_layer_t *layer = lv_event_get_layer(event);
    const int block = px(24);
    lv_draw_rect_dsc_t dsc;
    lv_draw_rect_dsc_init(&dsc);
    dsc.bg_color = kWhite;
    dsc.bg_opa = LV_OPA_20;
    dsc.radius = 0;
    dsc.border_width = 0;
    int row = 0;
    for(int y = area.y1; y <= area.y2; y += block, ++row) {
        int column = 0;
        for(int x = area.x1; x <= area.x2; x += block, ++column) {
            if(((row + column) & 1) != 0) continue;
            const lv_area_t cell{
                x, y, std::min(x + block - 1, static_cast<int>(area.x2)),
                std::min(y + block - 1, static_cast<int>(area.y2))};
            lv_draw_rect(layer, &dsc, &cell);
        }
    }
}

// Lane cells use the same 110-unit glyph family as the hero maneuver, shrunk
// so the arrow keeps a comfortable inset inside the rounded chip.
constexpr double kLaneGlyphScale = 0.215;
constexpr double kLaneChipSize = 36.0;
constexpr double kLaneChipGap = 16.0;
constexpr double kLaneTop = 136.0;
// Non-recommended lanes use semi-transparent white so the map still shows
// through while the arrows stay clearly legible.
constexpr lv_color_t kLaneInk = kWhite;

int lane_glyph_shape(moto_lane_turn_t turn, LaneArrowPoint *points) {
    switch(turn) {
        // Right-angle elbows; LVGL's round caps render the corner as an arc.
        case MOTO_UI_LANE_LEFT:
            points[0] = {82.0F, 108.0F};
            points[1] = {82.0F, 42.0F};
            points[2] = {28.0F, 42.0F};
            return 3;
        case MOTO_UI_LANE_SLIGHT_LEFT:
            points[0] = {80.0F, 108.0F};
            points[1] = {80.0F, 72.0F};
            points[2] = {20.0F, 12.0F};
            return 3;
        case MOTO_UI_LANE_SLIGHT_RIGHT:
            points[0] = {36.0F, 108.0F};
            points[1] = {36.0F, 72.0F};
            points[2] = {96.0F, 12.0F};
            return 3;
        case MOTO_UI_LANE_RIGHT:
            points[0] = {34.0F, 108.0F};
            points[1] = {34.0F, 42.0F};
            points[2] = {88.0F, 42.0F};
            return 3;
        case MOTO_UI_LANE_UTURN:
            points[0] = {88.0F, 102.0F};
            points[1] = {88.0F, 50.0F};
            points[2] = {82.0F, 33.0F};
            points[3] = {69.0F, 23.0F};
            points[4] = {51.0F, 20.0F};
            points[5] = {34.0F, 27.0F};
            points[6] = {25.0F, 43.0F};
            points[7] = {25.0F, 84.0F};
            return 8;
        case MOTO_UI_LANE_STRAIGHT:
        case MOTO_UI_LANE_UNKNOWN:
        default:
            points[0] = {58.0F, 110.0F};
            points[1] = {58.0F, 5.0F};
            return 2;
    }
}

void lane_line(lv_layer_t *layer, lv_point_precise_t p1,
               lv_point_precise_t p2, int width, lv_color_t colour,
               lv_opa_t opa) {
    lv_draw_line_dsc_t line;
    lv_draw_line_dsc_init(&line);
    line.color = colour;
    line.opa = opa;
    line.width = width;
    line.round_start = 1;
    line.round_end = 1;
    line.p1 = p1;
    line.p2 = p2;
    lv_draw_line(layer, &line);
}

void draw_lane_glyph(lv_layer_t *layer, const LaneArrowPoint *shape, int count,
                     double origin_x, double origin_y, moto_lane_turn_t turn,
                     lv_color_t colour, lv_opa_t opa = LV_OPA_COVER) {
    const double s = kLaneGlyphScale;
    const int width = std::max(1, static_cast<int>(px(14.0 * s)));
    const auto x_of = [&](double gx) {
        return static_cast<lv_value_precise_t>(px(origin_x + gx * s));
    };
    const auto y_of = [&](double gy) {
        return static_cast<lv_value_precise_t>(px(origin_y + gy * s));
    };
    const double head = 24.0;
    const double wing = 18.0;

    // 90° turns get a quarter-circle elbow plus an open chevron head, matching
    // the hero arrow's rounded silhouette at lane size.
    if(turn == MOTO_UI_LANE_LEFT || turn == MOTO_UI_LANE_RIGHT) {
        const bool right = turn == MOTO_UI_LANE_RIGHT;
        const double r = 16.0;
        const double stem_x = right ? 34.0 : 82.0;
        // Lane icons keep a slightly longer horizontal bar than the hero art.
        const double tip_x = right ? 88.0 : 28.0;
        const double center_x = right ? stem_x + r : stem_x - r;
        const double center_y = 42.0 + r;

        lane_line(layer, {x_of(stem_x), y_of(108)},
                  {x_of(stem_x), y_of(42 + r)}, width, colour, opa);

        lv_draw_arc_dsc_t corner;
        lv_draw_arc_dsc_init(&corner);
        corner.color = colour;
        corner.opa = opa;
        corner.width = width;
        corner.rounded = 1;
        corner.center = {
            static_cast<int32_t>(px(origin_x + center_x * s)),
            static_cast<int32_t>(px(origin_y + center_y * s)),
        };
        corner.radius = std::max(1, static_cast<int>(px(r * s)));
        corner.start_angle = right ? 180 : 270;
        corner.end_angle = right ? 270 : 359;
        lv_draw_arc(layer, &corner);

        const double base_x = right ? tip_x - head : tip_x + head;
        // Shaft reaches the tip so the bar and chevron join without a gap.
        lane_line(layer, {x_of(center_x), y_of(42)},
                  {x_of(tip_x), y_of(42)}, width, colour, opa);

        const lv_point_precise_t tip = {x_of(tip_x), y_of(42)};
        lane_line(layer, {x_of(base_x), y_of(42 - wing)}, tip,
                  width, colour, opa);
        lane_line(layer, {x_of(base_x), y_of(42 + wing)}, tip,
                  width, colour, opa);
        return;
    }

    lv_point_precise_t points[8]{};
    for(int point = 0; point < count; ++point) {
        points[point] = {x_of(shape[point].x), y_of(shape[point].y)};
    }
    const lv_point_precise_t tip = points[count - 1];
    const double dx = static_cast<double>(tip.x - points[count - 2].x);
    const double dy = static_cast<double>(tip.y - points[count - 2].y);
    const double length = std::max(1.0, std::hypot(dx, dy));
    const double ux = dx / length;
    const double uy = dy / length;
    const lv_point_precise_t base = {
        static_cast<lv_value_precise_t>(tip.x - ux * px(head * s)),
        static_cast<lv_value_precise_t>(tip.y - uy * px(head * s)),
    };
    const double wing_px = px(wing * s);
    lane_line(layer, {static_cast<lv_value_precise_t>(base.x - uy * wing_px),
                      static_cast<lv_value_precise_t>(base.y + ux * wing_px)},
              tip, width, colour, opa);
    lane_line(layer, {static_cast<lv_value_precise_t>(base.x + uy * wing_px),
                      static_cast<lv_value_precise_t>(base.y - ux * wing_px)},
              tip, width, colour, opa);

    lv_draw_line_dsc_t line;
    lv_draw_line_dsc_init(&line);
    line.color = colour;
    line.opa = opa;
    line.width = width;
    line.round_start = 1;
    line.round_end = 1;
    line.points = points;
    line.point_cnt = count;
    lv_draw_line(layer, &line);
}

void draw_design_lane(lv_layer_t *layer, int center_x, int base_y, int height,
                      moto_lane_turn_t turn, lv_color_t color, int width) {
    LaneArrowPoint shape[8]{};
    const int count = lane_glyph_shape(turn, shape);
    const double scale = static_cast<double>(height) / 110.0;
    const double origin_x = center_x - 58.0 * scale;
    const double origin_y = base_y - 110.0 * scale;
    lv_point_precise_t points[8]{};
    for(int i = 0; i < count; ++i) {
        points[i] = {np(origin_x + shape[i].x * scale),
                     np(origin_y + shape[i].y * scale)};
    }
    const lv_point_precise_t tip = points[count - 1];
    const lv_point_precise_t previous = points[count - 2];
    const double dx = tip.x - previous.x;
    const double dy = tip.y - previous.y;
    const double length = std::max(1.0, std::hypot(dx, dy));
    const double ux = dx / length;
    const double uy = dy / length;
    const double head = 42.0 * scale;
    const double wing = 32.0 * scale;
    const lv_point_precise_t base{np(tip.x - ux * head), np(tip.y - uy * head)};
    const lv_point_precise_t chevron[3] = {
        {np(base.x - uy * wing), np(base.y + ux * wing)}, tip,
        {np(base.x + uy * wing), np(base.y - ux * wing)}};
    draw_round_polyline(layer,color,LV_OPA_COVER,width,chevron,3);
    draw_round_polyline(layer,color,LV_OPA_COVER,width,points,count);
}

void draw_lane_panel(lv_event_t *event) {
    if(ui.nav_lane_count == 0) return;
    lv_layer_t *layer = lv_event_get_layer(event);
    const NavLayoutSpec spec = navigation_layout();
    const int layout = nav_style_effective & 3;
    const int theme = nav_style_effective >> 2;
    lv_color_t inactive = LV_COLOR_MAKE(0x46, 0x52, 0x5F);
    if(theme == 1) inactive = LV_COLOR_MAKE(0xA9, 0xB4, 0xC2);
    if(theme == 3) inactive = LV_COLOR_MAKE(0x6A, 0x56, 0x80);
    if(layout == 1 && theme != 1 && theme != 3) {
        inactive = LV_COLOR_MAKE(0x4B, 0x57, 0x64);
    }
    int gap = spec.lane_gap;
    if(ui.nav_lane_count > 3) gap = layout == 3 ? 36 : 30;
    for(int index = 0; index < ui.nav_lane_count; ++index) {
        const bool recommended =
            (ui.nav_lane_recommended_mask & (1U << index)) != 0U;
        const int center_x = nd(static_cast<int>(
            233.0 + (index - (ui.nav_lane_count - 1) * 0.5) * gap));
        const auto turn = static_cast<moto_lane_turn_t>(ui.nav_lane_turns[index]);
        draw_design_lane(layer,center_x,spec.lane_base_y,spec.lane_height,turn,
                         recommended ? nav_palette.route : inactive,
                         recommended && layout != 1 ? 5 : 4);
        if(layout == 2 && recommended) {
            design_panel(layer,center_x - 14,136,28,4,2,nav_palette.route,
                         LV_OPA_COVER,nav_palette.route,LV_OPA_TRANSP,0);
        }
    }
}

// Progress ring hugs the inside edge of the round screen. The reference arc
// runs from 12 o'clock counter-clockwise to about (71, 310) in design space,
// which maps to the 130..270 degree sweep used by lv_draw_arc.
void draw_nav_progress(lv_event_t *event) {
    PROF_T0();
    lv_obj_t *object = lv_event_get_target_obj(event);
    lv_area_t area;
    lv_obj_get_coords(object, &area);
    lv_layer_t *layer = lv_event_get_layer(event);
    const int center_x = area.x1 + px(180.0);
    const int center_y = area.y1 + px(180.0);
    // Thin ring whose outer edge sits on the physical bezel.
    const int ring_width = static_cast<int>(px(6.5));
    const int radius = MOTO_UI_CANVAS_WIDTH / 2 - ring_width / 2 - 1;

    // One continuous arc, not stitched segments: lv_draw_arc produces a
    // single anti-aliased band with true rounded ends, so there are no
    // joints or scallops anywhere along the sweep.
    const auto draw_arc = [&](lv_color_t color, float from_deg, float to_deg) {
        lv_draw_arc_dsc_t arc;
        lv_draw_arc_dsc_init(&arc);
        arc.color = color;
        arc.opa = LV_OPA_COVER;
        arc.width = ring_width;
        arc.rounded = 1;
        arc.center = {center_x, center_y};
        arc.radius = radius;
        arc.start_angle = from_deg;
        arc.end_angle = to_deg;
        lv_draw_arc(layer, &arc);
    };
    draw_arc(kRoadMinor, 130.0F, 270.0F);

    const int percent = std::min<int>(100, ui.nav_progress_percent);
    if(percent > 0) {
        draw_arc(ui.nav_progress_color,
                 270.0F - static_cast<float>(percent) * 1.4F, 270.0F);
    }

    lv_draw_rect_dsc_t dot;
    lv_draw_rect_dsc_init(&dot);
    dot.radius = LV_RADIUS_CIRCLE;
    dot.bg_color = kRed;
    dot.bg_opa = LV_OPA_COVER;
    dot.border_opa = LV_OPA_TRANSP;
    const int dot_radius = px(4.5);
    const lv_area_t dot_area{
        center_x - dot_radius, center_y - radius - dot_radius,
        center_x + dot_radius, center_y - radius + dot_radius};
    lv_draw_rect(layer, &dot, &dot_area);
    PROF_ADD(3);
}

void draw_pairing_devices(lv_layer_t *layer, const lv_area_t &area, bool connecting) {
    const auto at = [&area](int x, int y) -> lv_point_precise_t {
        return {static_cast<lv_value_precise_t>(area.x1 + px(x)),
                static_cast<lv_value_precise_t>(area.y1 + px(y))};
    };

    // The round instrument and the phone sit on the same optical axis.
    const auto dial = at(31, 74);
    draw_disc(layer, dial.x, dial.y, px(54), kSoft, LV_OPA_COVER);
    draw_disc(layer, dial.x, dial.y, px(50), kGraphite, LV_OPA_COVER);
    draw_disc(layer, dial.x, dial.y, px(43), kBlack, LV_OPA_COVER);
    const lv_point_precise_t pointer[] = {at(23, 82), at(31, 62), at(39, 82), at(31, 78), at(23, 82)};
    draw_segment(layer, kWhite, px(2), LV_OPA_COVER, pointer, 5);

    lv_draw_rect_dsc_t frame;
    lv_draw_rect_dsc_init(&frame);
    frame.radius = px(7);
    frame.bg_color = kBlack;
    frame.border_color = kWhite;
    frame.border_width = px(2);
    const lv_area_t phone = {area.x1 + px(102), area.y1 + px(40),
                             area.x1 + px(138), area.y1 + px(107)};
    lv_draw_rect(layer, &frame, &phone);
    const lv_point_precise_t receiver[] = {at(117, 46), at(123, 46)};
    const lv_point_precise_t home[] = {at(115, 101), at(125, 101)};
    draw_segment(layer, kSoft, px(2), LV_OPA_COVER, receiver, 2);
    draw_segment(layer, kSoft, px(2), LV_OPA_COVER, home, 2);

    for(int i = 0; i < 3; ++i) {
        // The central discovers the peripheral. Light moves from the phone
        // toward the dial only during the handshake; waiting stays still.
        const auto dot = at(68 + i * 11, 74);
        const double wave = std::cos((ui.lifecycle_phase_deg + 100 * i) * kPi / 180.0);
        const auto opacity = static_cast<lv_opa_t>(connecting ? 158 + 85 * wave : 200);
        draw_disc(layer, dot.x, dot.y, px(3), kIce, opacity);
    }
}

void draw_connection_symbol(lv_event_t *event) {
    lv_obj_t *object = lv_event_get_target_obj(event);
    lv_area_t area;
    lv_obj_get_coords(object, &area);
    lv_layer_t *layer = lv_event_get_layer(event);
    const int center_x = area.x1 + px(75);
    const int center_y = area.y1 + px(73);
    const double phase = ui.lifecycle_phase_deg * kPi / 180.0;

    if(ui.lifecycle_visual == LifecycleVisual::Connected) {
        const int pulse = static_cast<int>(px(67) +
            std::lround((std::sin(phase) + 1.0) * px(3.0)));
        lv_draw_arc_dsc_t halo;
        lv_draw_arc_dsc_init(&halo);
        halo.color = kGreen;
        halo.width = px(3);
        halo.opa = LV_OPA_50;
        halo.rounded = 1;
        halo.center = {center_x, center_y};
        halo.radius = pulse;
        halo.start_angle = 0;
        halo.end_angle = 360;
        lv_draw_arc(layer, &halo);
        draw_disc(layer, center_x, center_y, px(92), kGreen, LV_OPA_COVER);
        const lv_point_precise_t check[] = {
            {static_cast<lv_value_precise_t>(area.x1 + px(53)),
             static_cast<lv_value_precise_t>(area.y1 + px(74))},
            {static_cast<lv_value_precise_t>(area.x1 + px(69)),
             static_cast<lv_value_precise_t>(area.y1 + px(89))},
            {static_cast<lv_value_precise_t>(area.x1 + px(99)),
             static_cast<lv_value_precise_t>(area.y1 + px(55))},
        };
        draw_segment(layer, kBlack, px(9), LV_OPA_COVER, check, 3);
        return;
    }

    if(ui.lifecycle_visual == LifecycleVisual::Ready ||
       ui.lifecycle_visual == LifecycleVisual::Planning) {
        const lv_point_precise_t route[] = {
            {static_cast<lv_value_precise_t>(area.x1 + px(34)),
             static_cast<lv_value_precise_t>(area.y1 + px(113))},
            {static_cast<lv_value_precise_t>(area.x1 + px(50)),
             static_cast<lv_value_precise_t>(area.y1 + px(91))},
            {static_cast<lv_value_precise_t>(area.x1 + px(80)),
             static_cast<lv_value_precise_t>(area.y1 + px(98))},
            {static_cast<lv_value_precise_t>(area.x1 + px(111)),
             static_cast<lv_value_precise_t>(area.y1 + px(48))},
        };
        draw_segment(layer, kGraphite, px(12), LV_OPA_COVER, route, 4);
        draw_segment(layer, kWhite, px(5), LV_OPA_COVER, route, 4);
        draw_disc(layer, route[0].x, route[0].y, px(16), kWhite,
                  LV_OPA_COVER);

        lv_draw_arc_dsc_t pin;
        lv_draw_arc_dsc_init(&pin);
        pin.color = kWhite;
        pin.width = px(5);
        pin.opa = LV_OPA_COVER;
        pin.rounded = 1;
        pin.center = {static_cast<lv_coord_t>(route[3].x),
                      static_cast<lv_coord_t>(route[3].y)};
        pin.radius = px(13);
        pin.start_angle = 0;
        pin.end_angle = 360;
        lv_draw_arc(layer, &pin);
        draw_disc(layer, route[3].x, route[3].y, px(7), kWhite,
                  LV_OPA_COVER);

        if(ui.lifecycle_visual == LifecycleVisual::Planning) {
            // A single travelling bead communicates progress without a
            // processor-heavy full-screen animation.
            const double t =
                static_cast<double>(ui.lifecycle_phase_deg % 120U) / 120.0;
            const int segment = std::min(2, static_cast<int>(t * 3.0));
            const double local = t * 3.0 - segment;
            const int x = static_cast<int>(std::lround(
                route[segment].x +
                (route[segment + 1].x - route[segment].x) * local));
            const int y = static_cast<int>(std::lround(
                route[segment].y +
                (route[segment + 1].y - route[segment].y) * local));
            draw_disc(layer, x, y, px(12), kWhite, LV_OPA_COVER);
        } else {
            const lv_opa_t ready_opa = static_cast<lv_opa_t>(
                150 + std::lround((std::sin(phase) + 1.0) * 40.0));
            draw_disc(layer, route[0].x, route[0].y, px(25), kWhite,
                      ready_opa);
        }
        return;
    }

    draw_pairing_devices(layer, area, ui.lifecycle_visual == LifecycleVisual::PhoneConnecting);
}

void set_layer_opacity(void *object, int32_t opacity) {
    lv_obj_set_style_opa(static_cast<lv_obj_t *>(object), opacity, 0);
}

#if defined(ESP_PLATFORM)
// ---------------------------------------------------------------------------
// Navigation compositor.
//
// LVGL repaints every object that intersects an invalidated area, so a
// full-screen map that changes on every frame drags the whole overlay with it:
// labels, cards, the 42 compass ticks and the vector manoeuvre glyph were
// re-rasterised every frame, which is where ~225 ms per frame went.
//
// The navigation page therefore runs its own frame loop:
//   * a second, panel-less LVGL display renders the navigation widgets into a
//     full-screen ARGB8888 buffer, and only the areas LVGL invalidated are
//     redrawn - a text change costs its own small rectangle, nothing else;
//   * the compositor rasterises the map straight into a full-screen RGB565
//     framebuffer, blends the overlay buffer over it and pushes the frame
//     itself;
//   * LVGL's main display refresh is paused while that runs.
// ---------------------------------------------------------------------------
extern "C" void board_port_set_main_refresh(bool enabled);
extern "C" esp_err_t board_port_push_frame(const void *pixels, bool wait_te);
extern "C" esp_err_t board_port_push_rect(int x1, int y1, int x2, int y2,
                                          const void *pixels, bool wait_te);

// Measured: 4x4 blocks cut the empty-pixel reads of the thin glyph strokes but
// lost 1 ms per frame to the extra block bookkeeping, so stay at 8.
constexpr int kCoverageBlock = 8;
constexpr int kCoverageCols =
    (MOTO_UI_CANVAS_WIDTH + kCoverageBlock - 1) / kCoverageBlock;
constexpr int kCoverageRows =
    (MOTO_UI_CANVAS_HEIGHT + kCoverageBlock - 1) / kCoverageBlock;

// The frame is composed band by band inside internal SRAM. A pixel written to
// PSRAM costs ~250 ns as a random 16-bit store; the same store in SRAM costs a
// couple of nanoseconds, and the QSPI DMA can only be fed from SRAM at 80 MHz
// anyway. Two bands alternate because the panel IO keeps the previous transfer
// in flight until the next push issues its command.
//
// Eight rows keep the pair at 14.9 KB so the bands coexist with the Bluetooth
// controller's internal DRAM allocations. A band drains in ~0.19 ms, far inside
// its geometry work, so the pipeline still overlaps.
constexpr int kBandRows = 8;
constexpr int kBandBuffers = 2;

struct NavCompositor {
    lv_display_t *overlay_display = nullptr;
    lv_obj_t *overlay_root = nullptr;
    std::uint32_t *overlay_pixels = nullptr;
    std::uint16_t *bands[kBandBuffers]{};
    std::uint8_t *coverage = nullptr;
    lv_timer_t *timer = nullptr;
    bool ready = false;
    bool running = false;
    std::uint64_t frames = 0;
    std::uint64_t us_widgets = 0;
    std::uint64_t us_fill = 0;
    std::uint64_t us_geometry = 0;
    std::uint64_t us_overlay = 0;
    std::uint64_t us_push = 0;
    std::uint64_t us_total = 0;
    std::uint64_t us_total_max = 0;
    std::int64_t last_log_us = 0;
};

NavCompositor compositor;

void overlay_flush_noop(lv_display_t *display, const lv_area_t *area,
                        uint8_t *pixels) {
    LV_UNUSED(area);
    LV_UNUSED(pixels);
    lv_display_flush_ready(display);
}

// Per 8x8 block flag: does the overlay carry any alpha there? The blend skips
// every empty block, so a mostly empty overlay costs almost nothing.
void refresh_coverage(const std::uint32_t *source, std::size_t stride,
                      const lv_area_t &area) {
    const int bx0 = std::max<int>(area.x1, 0) / kCoverageBlock;
    const int bx1 =
        std::min<int>(area.x2, MOTO_UI_CANVAS_WIDTH - 1) / kCoverageBlock;
    const int by0 = std::max<int>(area.y1, 0) / kCoverageBlock;
    const int by1 =
        std::min<int>(area.y2, MOTO_UI_CANVAS_HEIGHT - 1) / kCoverageBlock;
    for(int by = by0; by <= by1; ++by) {
        for(int bx = bx0; bx <= bx1; ++bx) {
            bool any = false;
            const int y_end = std::min((by + 1) * kCoverageBlock,
                                       MOTO_UI_CANVAS_HEIGHT);
            const int x_end = std::min((bx + 1) * kCoverageBlock,
                                       MOTO_UI_CANVAS_WIDTH);
            for(int y = by * kCoverageBlock; y < y_end && !any; ++y) {
                const std::uint32_t *row = source +
                    static_cast<std::size_t>(y) * stride +
                    bx * kCoverageBlock;
                for(int x = bx * kCoverageBlock; x < x_end; ++x) {
                    if((row[x - bx * kCoverageBlock] >> 24) != 0) {
                        any = true;
                        break;
                    }
                }
            }
            compositor.coverage[by * kCoverageCols + bx] = any ? 1U : 0U;
        }
    }
}

// RGB565 blend with two multiplies instead of three per-channel divisions.
// `alpha` is 0..256 so the shift is exact enough for a pulsing overlay.
inline std::uint16_t blend565(std::uint16_t dst, std::uint16_t src,
                              unsigned alpha) {
    const unsigned inverse = 256U - alpha;
    // Red and blue blended separately — see canvas_mix for why the joint
    // 0xF81F mask spills red's low product bits into the blue field.
    const unsigned red =
        ((((src >> 11) & 0x1FU) * alpha +
          ((dst >> 11) & 0x1FU) * inverse) >> 8) & 0x1FU;
    const unsigned green =
        ((((src >> 5) & 0x3FU) * alpha +
          ((dst >> 5) & 0x3FU) * inverse) >> 8) & 0x3FU;
    const unsigned blue =
        (((src & 0x1FU) * alpha + (dst & 0x1FU) * inverse) >> 8) & 0x1FU;
    return static_cast<std::uint16_t>((red << 11) | (green << 5) | blue);
}

void compositor_blend_overlay(std::uint16_t *target, int band_y, int band_rows) {
    const std::uint32_t *source = compositor.overlay_pixels;
    static_assert(kBandRows % kCoverageBlock == 0,
                  "a band must not straddle a coverage row");
    // Row-major over contiguous covered runs: the overlay lives in PSRAM, and
    // walking a run in x keeps the reads sequential instead of hopping between
    // blocks.
    for(int y = band_y; y < band_y + band_rows; ++y) {
        const std::uint8_t *cov =
            compositor.coverage + (y / kCoverageBlock) * kCoverageCols;
        const std::uint32_t *const src_row = source + y * MOTO_UI_CANVAS_WIDTH;
        std::uint16_t *const dst_row =
            target + (y - band_y) * MOTO_UI_CANVAS_WIDTH;
        int bx = 0;
        while(bx < kCoverageCols) {
            if(cov[bx] == 0) {
                ++bx;
                continue;
            }
            int run_end = bx + 1;
            while(run_end < kCoverageCols && cov[run_end] != 0) ++run_end;
            const int x_end =
                std::min(run_end * kCoverageBlock, MOTO_UI_CANVAS_WIDTH);
            for(int x = bx * kCoverageBlock; x < x_end; ++x) {
                const std::uint32_t pixel = src_row[x];
                const unsigned alpha = pixel >> 24;
                if(alpha == 0) continue;
                const std::uint16_t source565 = static_cast<std::uint16_t>(
                    (((pixel >> 16) & 0xFFU) >> 3) << 11 |
                    (((pixel >> 8) & 0xFFU) >> 2) << 5 |
                    ((pixel & 0xFFU) >> 3));
                if(alpha >= 255U) {
                    dst_row[x] = canvas_swapped(source565);
                    continue;
                }
                dst_row[x] = canvas_swapped(blend565(
                    canvas_swapped(dst_row[x]), source565, alpha + 1U));
            }
            bx = run_end;
        }
    }
}

void compositor_frame() {
    const std::int64_t frame_start = esp_timer_get_time();

    // LVGL clears the redraw area itself because the overlay format carries
    // alpha, so the cache needs no separate wipe before the redraw.
    lv_display_t *const overlay = compositor.overlay_display;
    lv_area_t dirty[LV_INV_BUF_SIZE];
    std::uint32_t dirty_count = 0;
    for(std::uint32_t i = 0;
        i < overlay->inv_p && i < LV_INV_BUF_SIZE; ++i) {
        dirty[dirty_count] = overlay->inv_areas[i];
        ++dirty_count;
    }
    // A batched refresh would redraw the union of the pending areas, which
    // costs more than it saves, so every dirty frame is drawn immediately.
    if(dirty_count != 0) {
        lv_refr_now(overlay);
        for(std::uint32_t i = 0; i < dirty_count; ++i) {
            refresh_coverage(compositor.overlay_pixels, MOTO_UI_CANVAS_WIDTH,
                             dirty[i]);
        }
    }
    const std::int64_t after_widgets = esp_timer_get_time();

    const std::uint16_t background = canvas_pixel(
        lv_obj_get_style_bg_color(ui.screen, LV_PART_MAIN));
    std::int64_t fill_us = 0;
    std::int64_t geometry_us = 0;
    std::int64_t overlay_us = 0;
    std::int64_t push_us = 0;
    geo_collect();
    int band_index = 0;
    for(int band_y = 0; band_y < MOTO_UI_CANVAS_HEIGHT;
        band_y += kBandRows) {
        const int band_rows = std::min(kBandRows,
                                       MOTO_UI_CANVAS_HEIGHT - band_y);
        std::uint16_t *const band = compositor.bands[band_index];
        band_index = (band_index + 1) % kBandBuffers;
        canvas_target.pixels = band;
        canvas_target.origin_y = band_y;
        canvas_target.rows = band_rows;

        const std::int64_t t0 = esp_timer_get_time();
        // The design mockups use a plain circular clip with no drawn bezel
        // annuli. The baked ring-alpha fill produced four concentric dark rings
        // ("一圈一圈的") that are especially visible on the light themes, so the
        // compositor fills a flat background and lets the hardware round mask
        // define the edge.
        canvas_fill(background);
        const std::int64_t t1 = esp_timer_get_time();
        map_render_geometry(true);
        const std::int64_t t2 = esp_timer_get_time();
        compositor_blend_overlay(band, band_y, band_rows);
        const std::int64_t t4 = esp_timer_get_time();
        // The panel is only 60 Hz while a frame already spans several refresh
        // periods, so waiting for the tear-effect edge no longer keeps the
        // write ahead of the scan: it only stalls the pipeline for 7-15 ms.
        board_port_push_rect(0, band_y, MOTO_UI_CANVAS_WIDTH,
                             band_y + band_rows, band, false);
        const std::int64_t t5 = esp_timer_get_time();
        fill_us += t1 - t0;
        geometry_us += t2 - t1;
        overlay_us += t4 - t2;
        push_us += t5 - t4;
    }
    const std::int64_t frame_end = esp_timer_get_time();

    ++compositor.frames;
    compositor.us_widgets +=
        static_cast<std::uint64_t>(after_widgets - frame_start);
    compositor.us_fill += static_cast<std::uint64_t>(fill_us);
    compositor.us_geometry += static_cast<std::uint64_t>(geometry_us);
    compositor.us_overlay += static_cast<std::uint64_t>(overlay_us);
    compositor.us_push += static_cast<std::uint64_t>(push_us);
    const std::uint64_t total =
        static_cast<std::uint64_t>(frame_end - frame_start);
    compositor.us_total += total;
    compositor.us_total_max = std::max(compositor.us_total_max, total);

    if(frame_end - compositor.last_log_us > 5'000'000) {
        const double frames = static_cast<double>(std::max<std::uint64_t>(
            compositor.frames, 1));
        const double window_us =
            static_cast<double>(frame_end - compositor.last_log_us);
        std::printf("nav comp: %.1f fps, frame %.1f/%.1f ms avg/max, "
                    "widgets %.1f fill %.1f geo %.1f overlay %.1f "
                    "push %.1f\n",
                    frames * 1'000'000.0 / window_us,
                    static_cast<double>(compositor.us_total) / frames / 1000.0,
                    static_cast<double>(compositor.us_total_max) / 1000.0,
                    static_cast<double>(compositor.us_widgets) / frames / 1000.0,
                    static_cast<double>(compositor.us_fill) / frames / 1000.0,
                    static_cast<double>(compositor.us_geometry) / frames / 1000.0,
                    static_cast<double>(compositor.us_overlay) / frames / 1000.0,
                    static_cast<double>(compositor.us_push) / frames / 1000.0);
        compositor.frames = 0;
        compositor.us_widgets = 0;
        compositor.us_fill = 0;
        compositor.us_geometry = 0;
        compositor.us_overlay = 0;
        compositor.us_push = 0;
        compositor.us_total = 0;
        compositor.us_total_max = 0;
        compositor.last_log_us = frame_end;
    }
}

void compositor_tick(lv_timer_t *timer) {
    LV_UNUSED(timer);
    if(!compositor.running) return;
    compositor_frame();
}

bool compositor_running() { return compositor.running; }

bool compositor_init() {
    if(compositor.ready) return true;
    const std::uint32_t overlay_bytes =
        static_cast<std::uint32_t>(MOTO_UI_CANVAS_WIDTH) *
        static_cast<std::uint32_t>(MOTO_UI_CANVAS_HEIGHT) * 4U;
    auto *overlay = static_cast<std::uint32_t *>(
        heap_caps_malloc(overlay_bytes, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    if(overlay == nullptr) return false;
    std::memset(overlay, 0, overlay_bytes);

    const std::size_t band_bytes =
        static_cast<std::size_t>(MOTO_UI_CANVAS_WIDTH) * kBandRows * 2U;
    for(auto &band : compositor.bands) {
        band = static_cast<std::uint16_t *>(
            heap_caps_malloc(band_bytes, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT));
        if(band == nullptr) return false;
        std::memset(band, 0, band_bytes);
    }

    const std::size_t coverage_bytes =
        static_cast<std::size_t>(kCoverageCols) * kCoverageRows;
    compositor.coverage = static_cast<std::uint8_t *>(
        heap_caps_malloc(coverage_bytes, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT));
    if(compositor.coverage == nullptr) return false;
    std::memset(compositor.coverage, 0, coverage_bytes);

    lv_display_t *const main_display = lv_display_get_default();
    lv_display_t *const display =
        lv_display_create(MOTO_UI_CANVAS_WIDTH, MOTO_UI_CANVAS_HEIGHT);
    if(display == nullptr) return false;
    lv_display_set_color_format(display, LV_COLOR_FORMAT_ARGB8888);
    // Partial rendering was measured and lost: slicing a 206x176 dirty area
    // into 12-row strips re-runs LVGL's whole draw pipeline per strip, which
    // costs more than rasterising straight into the cache.
    lv_display_set_buffers(display, overlay, nullptr, overlay_bytes,
                           LV_DISPLAY_RENDER_MODE_DIRECT);
    lv_display_set_flush_cb(display, overlay_flush_noop);
    lv_timer_pause(lv_display_get_refr_timer(display));
    // Creating a display makes it the default one; the boot and page screens
    // must keep resolving to the panel-attached display.
    if(main_display != nullptr) lv_display_set_default(main_display);

    lv_obj_t *const screen = lv_display_get_screen_active(display);
    lv_obj_set_style_bg_opa(screen, LV_OPA_TRANSP, 0);
    lv_obj_remove_flag(screen, LV_OBJ_FLAG_SCROLLABLE);

    compositor.overlay_display = display;
    compositor.overlay_pixels = overlay;
    compositor.overlay_root = make_layer(screen);
    lv_obj_add_flag(compositor.overlay_root, LV_OBJ_FLAG_HIDDEN);
    compositor.timer = lv_timer_create(compositor_tick, 8, nullptr);
    lv_timer_pause(compositor.timer);
    build_ring_table();
    // Ring annuli are no longer composited (see compositor_frame); skip baking
    // the block-averaged alpha plane so the PSRAM it would occupy stays free.
    // ring_alpha_q_ready stays false.
    compositor.ready = true;
    return true;
}

void compositor_start() {
    if(!compositor.ready || compositor.running) return;
    compositor.running = true;
    compositor.last_log_us = esp_timer_get_time();
    board_port_set_main_refresh(false);
    if(ui.nav_map_surface != nullptr) {
        lv_obj_add_flag(ui.nav_map_surface, LV_OBJ_FLAG_HIDDEN);
    }
    lv_obj_remove_flag(compositor.overlay_root, LV_OBJ_FLAG_HIDDEN);
    lv_obj_invalidate(compositor.overlay_root);
    lv_timer_resume(compositor.timer);
}

void compositor_stop() {
    if(!compositor.running) return;
    compositor.running = false;
    lv_timer_pause(compositor.timer);
    lv_obj_add_flag(compositor.overlay_root, LV_OBJ_FLAG_HIDDEN);
    if(ui.nav_map_surface != nullptr) {
        lv_obj_remove_flag(ui.nav_map_surface, LV_OBJ_FLAG_HIDDEN);
    }
    board_port_set_main_refresh(true);
}
#else
bool compositor_init() { return false; }
void compositor_start() {}
void compositor_stop() {}
bool compositor_running() { return false; }
#endif

void apply_lifecycle_content(LifecycleVisual visual) {
    ui.lifecycle_visual = visual;
    const char *title = "";
    const char *subtitle = "";
    lv_color_t title_color = kWhite;
    switch(visual) {
        case LifecycleVisual::PhoneOffline:
            title = "Waiting for phone";
            subtitle = "请打开手机应用";
            break;
        case LifecycleVisual::PhoneConnecting:
            title = "Connecting";
            subtitle = "正在建立连接";
            break;
        case LifecycleVisual::Connected:
            title = "Connected";
            subtitle = "连接成功";
            title_color = kGreen;
            break;
        case LifecycleVisual::Ready:
            title = "Ready to ride";
            subtitle = "请在手机选择目的地";
            break;
        case LifecycleVisual::Planning:
            title = "Building route";
            subtitle = "正在规划路线";
            break;
        case LifecycleVisual::Hidden:
            break;
    }
    lv_label_set_text(ui.nav_lifecycle_title, title);
    lv_label_set_text(ui.nav_lifecycle_subtitle, subtitle);
    lv_obj_set_style_text_color(ui.nav_lifecycle_title, title_color, 0);
    lv_obj_set_style_text_color(ui.nav_lifecycle_subtitle,
                                visual == LifecycleVisual::Connected
                                    ? kGreen : kSoft,
                                0);
    lv_obj_invalidate(ui.nav_lifecycle_symbol);
}

void lifecycle_fade_in();

void lifecycle_fade_out_complete(lv_anim_t *) {
    if(ui.nav_lifecycle == nullptr) return;
    if(ui.lifecycle_target == LifecycleVisual::Hidden) {
        ui.lifecycle_visual = LifecycleVisual::Hidden;
        lv_obj_add_flag(ui.nav_lifecycle, LV_OBJ_FLAG_HIDDEN);
        lv_obj_set_style_opa(ui.nav_lifecycle, LV_OPA_COVER, 0);
        return;
    }
    apply_lifecycle_content(ui.lifecycle_target);
    lifecycle_fade_in();
}

void lifecycle_fade_in() {
    lv_obj_remove_flag(ui.nav_lifecycle, LV_OBJ_FLAG_HIDDEN);
    lv_obj_set_style_opa(ui.nav_lifecycle, LV_OPA_TRANSP, 0);
    lv_anim_t fade;
    lv_anim_init(&fade);
    lv_anim_set_var(&fade, ui.nav_lifecycle);
    lv_anim_set_exec_cb(&fade, set_layer_opacity);
    lv_anim_set_values(&fade, LV_OPA_TRANSP, LV_OPA_COVER);
    lv_anim_set_duration(&fade, 220);
    lv_anim_set_path_cb(&fade, lv_anim_path_ease_out);
    lv_anim_start(&fade);
}

void transition_lifecycle(LifecycleVisual next) {
    if(ui.nav_lifecycle == nullptr) return;
    if(next == ui.lifecycle_target &&
       (next == ui.lifecycle_visual ||
        lv_obj_has_flag(ui.nav_lifecycle, LV_OBJ_FLAG_HIDDEN))) {
        return;
    }
    ui.lifecycle_target = next;
    lv_anim_delete(ui.nav_lifecycle, set_layer_opacity);
    if(ui.reduce_motion) {
        if(next == LifecycleVisual::Hidden) {
            ui.lifecycle_visual = LifecycleVisual::Hidden;
            lv_obj_add_flag(ui.nav_lifecycle, LV_OBJ_FLAG_HIDDEN);
        } else {
            apply_lifecycle_content(next);
            lv_obj_remove_flag(ui.nav_lifecycle, LV_OBJ_FLAG_HIDDEN);
            lv_obj_set_style_opa(ui.nav_lifecycle, LV_OPA_COVER, 0);
        }
        return;
    }
    if(ui.lifecycle_visual == LifecycleVisual::Hidden ||
       lv_obj_has_flag(ui.nav_lifecycle, LV_OBJ_FLAG_HIDDEN)) {
        if(next == LifecycleVisual::Hidden) return;
        apply_lifecycle_content(next);
        lifecycle_fade_in();
        return;
    }

    // Two opaque overlays (offline -> connecting -> connected -> ready). The
    // old fade-out exposed the navigation page for a few frames, which read as
    // a flicker during boot. Swap the content while the black layer stays
    // fully covering the page instead.
    if(next != LifecycleVisual::Hidden) {
        lv_anim_delete(ui.nav_lifecycle, set_layer_opacity);
        apply_lifecycle_content(next);
        lv_obj_set_style_opa(ui.nav_lifecycle, LV_OPA_COVER, 0);
        return;
    }

    lv_anim_t fade;
    lv_anim_init(&fade);
    lv_anim_set_var(&fade, ui.nav_lifecycle);
    lv_anim_set_exec_cb(&fade, set_layer_opacity);
    lv_anim_set_values(&fade,
                       lv_obj_get_style_opa(ui.nav_lifecycle, LV_PART_MAIN),
                       LV_OPA_TRANSP);
    lv_anim_set_duration(&fade, 140);
    lv_anim_set_path_cb(&fade, lv_anim_path_ease_in);
    lv_anim_set_completed_cb(&fade, lifecycle_fade_out_complete);
    lv_anim_start(&fade);
}

LifecycleVisual desired_lifecycle_visual() {
    if(ui.demo_active) {
        return LifecycleVisual::Hidden;
    }
    if(ui.phone_connection == MOTO_UI_PHONE_OFFLINE) {
        return LifecycleVisual::PhoneOffline;
    }
    if(ui.phone_connection == MOTO_UI_PHONE_CONNECTING) {
        return LifecycleVisual::PhoneConnecting;
    }
    if(ui.navigation_has_guidance) {
        return LifecycleVisual::Hidden;
    }
    if(ui.lifecycle_success_active) {
        return LifecycleVisual::Connected;
    }
    if(ui.navigation_route_request_in_flight) {
        return LifecycleVisual::Planning;
    }
    return LifecycleVisual::Ready;
}

void refresh_lifecycle() {
    transition_lifecycle(desired_lifecycle_visual());
}

void lifecycle_tick(lv_timer_t *) {
    if(ui.reduce_motion || ui.nav_lifecycle_symbol == nullptr ||
       ui.lifecycle_visual == LifecycleVisual::Hidden ||
       ui.lifecycle_visual == LifecycleVisual::PhoneOffline || ui.page != MOTO_UI_PAGE_NAVIGATION) {
        return;
    }
    const std::uint16_t step =
        ui.lifecycle_visual == LifecycleVisual::PhoneConnecting ? 9U : 5U;
    ui.lifecycle_phase_deg =
        static_cast<std::uint16_t>((ui.lifecycle_phase_deg + step) % 360U);
    lv_obj_invalidate(ui.nav_lifecycle_symbol);
}

void connection_success_timeout(lv_timer_t *timer) {
    lv_timer_pause(timer);
    ui.lifecycle_success_active = false;
    refresh_lifecycle();
}

void set_navigation_guidance_visible(bool visible) {
    lv_obj_t *objects[] = {
        ui.nav_chrome,
        ui.nav_maneuver,
        ui.nav_distance,
        ui.nav_distance_shadow,
        ui.nav_unit,
        ui.nav_unit_shadow,
        ui.nav_speed_gauge,
        ui.nav_speed,
        ui.nav_speed_unit,
        ui.nav_remaining_panel,
        ui.nav_remaining,
    };
    for(lv_obj_t *object : objects) {
        if(visible) {
            lv_obj_remove_flag(object, LV_OBJ_FLAG_HIDDEN);
        } else {
            lv_obj_add_flag(object, LV_OBJ_FLAG_HIDDEN);
        }
    }
    if(!visible) lv_obj_add_flag(ui.nav_limit, LV_OBJ_FLAG_HIDDEN);
}

/// The map is heading-up, so the compass needle points north at -heading.
void update_nav_compass(std::uint16_t heading_deg) {
    if(ui.nav_compass_ring == nullptr) return;
    if(ui.nav_compass_heading_deg == static_cast<int>(heading_deg)) return;
    ui.nav_compass_heading_deg = heading_deg;
    ui.nav_compass_heading_rad =
        static_cast<float>(heading_deg * kPi / 180.0);
    lv_obj_invalidate(ui.nav_compass_ring);
}

void update_guidance(const moto_ui_state_t *state) {
    uint8_t lane_count = state->lane_count;
    if(lane_count > MOTO_UI_LANE_CAPACITY) lane_count = MOTO_UI_LANE_CAPACITY;
    const uint8_t recommended_mask =
        lane_count == 0
            ? 0
            : static_cast<uint8_t>(state->lane_recommended_mask &
                                   ((1U << lane_count) - 1U));
    if(lane_count != ui.nav_lane_count ||
       recommended_mask != ui.nav_lane_recommended_mask) {
        ui.nav_lane_count = lane_count;
        ui.nav_lane_recommended_mask = recommended_mask;
        // Cells keep one fixed 24x24 size; the strip only recentres itself.
        lv_obj_invalidate(ui.nav_lane_panel);
    }
    const moto_signal_t previous_signal = ui.nav_signal;
    ui.nav_signal = state->signal;
    for(int index = 0; index < MOTO_UI_LANE_CAPACITY; ++index) {
        const uint8_t turn = index < lane_count
                                 ? state->lane_turns[index]
                                 : static_cast<uint8_t>(MOTO_UI_LANE_UNKNOWN);
        if(ui.nav_lane_turns[index] != turn) {
            ui.nav_lane_turns[index] = turn;
            if(index < lane_count) lv_obj_invalidate(ui.nav_lane_panel);
        }
    }

    const bool has_signal = ui.nav_signal != MOTO_UI_SIGNAL_UNKNOWN;
    char countdown[8] = "";
    if(has_signal && state->signal_countdown_s > 0) {
        std::snprintf(countdown, sizeof(countdown), "%us",
                      static_cast<unsigned>(state->signal_countdown_s));
    }
    // Every local style write forces a full style refresh (LVGL does not
    // short-circuit identical values), so only touch text/colour on change.
    if(std::strcmp(lv_label_get_text(ui.nav_signal_value), countdown) != 0) {
        lv_label_set_text(ui.nav_signal_value, countdown);
    }
    if(previous_signal != ui.nav_signal) {
        lv_color_t signal_colour = kGreen;
        if(ui.nav_signal == MOTO_UI_SIGNAL_RED) {
            signal_colour = kRed;
        } else if(ui.nav_signal == MOTO_UI_SIGNAL_YELLOW) {
            signal_colour = kAmber;
        }
        lv_obj_set_style_border_color(ui.nav_signal_ring, signal_colour, 0);
        lv_obj_invalidate(ui.nav_signal_ring);
    }
    if(has_signal) {
        lv_obj_remove_flag(ui.nav_signal_ring, LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_add_flag(ui.nav_signal_ring, LV_OBJ_FLAG_HIDDEN);
    }

    if(lane_count > 0) {
        lv_obj_remove_flag(ui.nav_lane_panel, LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_add_flag(ui.nav_lane_panel, LV_OBJ_FLAG_HIDDEN);
    }
}

void update_nav_status(const moto_ui_state_t *state) {
    const char *text = "";
    lv_color_t color = kQuiet;
    bool apply_color = true;
    if(ui.demo_active) {
        text = "DEMO RIDE";
        color = kWhite;
    } else if(state->mode != MOTO_UI_ARRIVED && state->route_point_count < 2) {
        // Empty navigation states are rendered by the full lifecycle surface,
        // never by a tiny diagnostic caption floating in a black screen.
        apply_color = false;
    } else {
        switch(state->mode) {
            case MOTO_UI_ACQUIRING_FIX: text = "ACQUIRING GPS"; color = kAmber; break;
            case MOTO_UI_REROUTING: text = "REROUTING"; color = kAmber; break;
            case MOTO_UI_OFFLINE: text = "ROUTE CACHED"; color = kQuiet; break;
            case MOTO_UI_ARRIVED: text = "ARRIVED"; color = kGreen; break;
            case MOTO_UI_NAVIGATING:
                if(state->online == 0) text = "NO HOTSPOT";
                break;
        }
    }
    // Runs on every navigation tick; identical writes still cost a full label
    // rebuild and style refresh, and the status text is usually constant.
    if(std::strcmp(lv_label_get_text(ui.nav_status), text) != 0) {
        lv_label_set_text(ui.nav_status, text);
    }
    if(apply_color &&
       !lv_color_eq(lv_obj_get_style_text_color(ui.nav_status, LV_PART_MAIN),
                    color)) {
        lv_obj_set_style_text_color(ui.nav_status, color, 0);
    }
}

moto_nav_style_t effective_navigation_style(moto_nav_style_t style) {
    return static_cast<moto_nav_style_t>(std::clamp(static_cast<int>(style), 0, 15));
}

void align_nav_label(lv_obj_t *label, int x, int y, int scale) {
    lv_obj_set_style_transform_scale(label, scale, 0);
    lv_obj_update_layout(label);
    lv_obj_set_style_transform_pivot_x(label, lv_obj_get_width(label) / 2, 0);
    lv_obj_set_style_transform_pivot_y(label, lv_obj_get_height(label) / 2, 0);
    lv_obj_align(label, LV_ALIGN_CENTER, nd(x - 233), nd(y - 233));
}

void layout_navigation_widgets() {
    const NavLayoutSpec spec = navigation_layout();
    const int layout = nav_style_effective & 3;

    lv_obj_set_pos(ui.nav_maneuver, 0, 0);
    lv_obj_set_size(ui.nav_maneuver, MOTO_UI_CANVAS_WIDTH, MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_style_text_font(ui.nav_distance, spec.distance_font, 0);
    lv_obj_set_style_text_letter_space(ui.nav_distance, 1, 0);
    lv_obj_set_style_text_align(ui.nav_distance, spec.distance_align, 0);
    lv_obj_set_style_transform_scale(ui.nav_distance, 256, 0);
    lv_obj_set_size(ui.nav_distance, spec.distance_w, 30);
    lv_obj_set_pos(ui.nav_distance, spec.distance_x, spec.distance_y);

    // Both readouts use transparent full-canvas containers. Their children are
    // aligned in native design coordinates and only their own glyphs repaint.
    for(lv_obj_t *container : {ui.nav_speed_gauge, ui.nav_remaining_panel}) {
        lv_obj_set_pos(container, 0, 0);
        lv_obj_set_size(container, MOTO_UI_CANVAS_WIDTH, MOTO_UI_CANVAS_HEIGHT);
        lv_obj_set_style_bg_opa(container, LV_OPA_TRANSP, 0);
        lv_obj_set_style_border_width(container, 0, 0);
        lv_obj_set_style_radius(container, 0, 0);
    }
    lv_obj_set_style_text_font(ui.nav_speed, &lv_font_montserrat_48, 0);
    align_nav_label(ui.nav_speed, spec.speed_x, spec.speed_y, spec.speed_scale);
    lv_obj_set_style_text_font(ui.nav_speed_unit, &lv_font_montserrat_16, 0);
    align_nav_label(ui.nav_speed_unit, spec.speed_x, spec.unit_y, spec.unit_scale);
    lv_obj_set_style_text_font(ui.nav_remaining, ensure_nav_cjk_font(), 0);
    align_nav_label(ui.nav_remaining, spec.remaining_x, spec.remaining_y,
                    spec.remaining_scale);
    lv_obj_set_style_text_font(ui.nav_remaining_caption, ensure_nav_cjk_font(), 0);
    lv_label_set_text(ui.nav_remaining_caption, "剩余");
    align_nav_label(ui.nav_remaining_caption, spec.remaining_x,
                    spec.caption_y != 0 ? spec.caption_y : spec.remaining_y, 160);

    const int limit_diameter = spec.limit_radius * 2 + 1;
    lv_obj_set_size(ui.nav_limit, limit_diameter, limit_diameter);
    lv_obj_set_pos(ui.nav_limit, spec.limit_x - spec.limit_radius,
                   spec.limit_y - spec.limit_radius);
    lv_obj_set_style_border_width(ui.nav_limit, spec.limit_border, 0);
    lv_obj_set_style_text_font(ui.nav_limit_value, spec.limit_font, 0);
    lv_obj_set_style_transform_scale(ui.nav_limit_value, spec.limit_scale, 0);
    lv_obj_update_layout(ui.nav_limit_value);
    lv_obj_set_style_transform_pivot_x(
        ui.nav_limit_value, lv_obj_get_width(ui.nav_limit_value) / 2, 0);
    lv_obj_set_style_transform_pivot_y(
        ui.nav_limit_value, lv_obj_get_height(ui.nav_limit_value) / 2, 0);
    lv_obj_center(ui.nav_limit_value);

    lv_obj_set_pos(ui.nav_signal_ring, 0, 0);
    lv_obj_set_size(ui.nav_signal_ring, MOTO_UI_CANVAS_WIDTH, MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_style_bg_opa(ui.nav_signal_ring, LV_OPA_TRANSP, 0);
    lv_obj_set_style_border_width(ui.nav_signal_ring, 0, 0);
    lv_obj_set_style_text_font(ui.nav_signal_value, &lv_font_montserrat_16, 0);
    lv_obj_set_style_transform_scale(ui.nav_signal_value, 256, 0);
    lv_obj_set_size(ui.nav_signal_value, 52, 22);
    lv_obj_set_style_text_align(ui.nav_signal_value, LV_TEXT_ALIGN_LEFT, 0);
    lv_obj_set_pos(ui.nav_signal_value,
                   spec.signal_x + (layout == 1 ? 68 : 62),
                   spec.signal_y + (spec.signal_h - 22) / 2);

    align_nav_label(ui.nav_compass_label, spec.compass_x, spec.compass_y, 176);
    align_nav_label(ui.nav_limit_caption, 121, 331, 160);
    align_nav_label(ui.nav_speed_caption, 233, 331, 160);
    lv_label_set_text(ui.nav_limit_caption, "限速");
    lv_label_set_text(ui.nav_speed_caption, "车速");

    lv_obj_set_style_text_font(ui.nav_street, ensure_nav_cjk_font(), 0);
    lv_obj_set_style_transform_scale(ui.nav_street, spec.street_scale, 0);
    lv_obj_set_style_transform_pivot_x(ui.nav_street, 0, 0);
    lv_obj_set_style_transform_pivot_y(ui.nav_street, 0, 0);
    lv_obj_set_style_text_align(ui.nav_street, LV_TEXT_ALIGN_LEFT, 0);
    lv_obj_set_style_text_outline_stroke_width(ui.nav_street, 0, 0);
    lv_obj_set_size(ui.nav_street, layout == 0 ? 100 : 130, 24);
    lv_obj_set_pos(ui.nav_street, spec.street_x, spec.street_y);

    lv_obj_set_size(ui.nav_marker, 30, 30);
    apply_map_view();
    lv_obj_invalidate(ui.nav_chrome);
    lv_obj_invalidate(ui.nav_lane_panel);
    lv_obj_invalidate(ui.nav_signal_ring);
    lv_obj_invalidate(ui.nav_maneuver);
}

void apply_navigation_theme(moto_nav_style_t style, bool night) {
    style = effective_navigation_style(style);
    static int applied_style = -1;
    static int applied_night = -1;
    const int style_value = static_cast<int>(style);
    nav_style_effective = style_value;
    if(style_value != applied_style || static_cast<int>(night) != applied_night) {
        applied_style = style_value;
        applied_night = night;
        nav_palette = navigation_palette(style, night);
        nav_ink = nav_palette.ink;
        nav_ink_dim = nav_palette.ink_dim;
        nav_ink_accent = nav_palette.route;
        nav_map_road = nav_palette.road;
        nav_map_land = nav_palette.land;
        nav_route_ink = nav_palette.route;
        nav_route_shadow_ink = nav_palette.route_shadow;
        switch(style_value & 3) {
            case 1: nav_route_shadow_width = (style_value >> 2) == 1 ? 20 : 18;
                    nav_route_width = 8; break;
            case 2: nav_route_shadow_width = 26; nav_route_width = 10; break;
            case 3: nav_route_shadow_width = 14; nav_route_width = 6; break;
            default: nav_route_shadow_width = (style_value >> 2) == 1 ? 24 : 22;
                     nav_route_width = 9; break;
        }
        lv_obj_set_style_bg_color(ui.screen, nav_palette.background, 0);
        lv_obj_set_style_bg_grad_dir(ui.screen, LV_GRAD_DIR_NONE, 0);
        for(lv_obj_t *label : {ui.nav_distance, ui.nav_speed, ui.nav_remaining,
                               ui.nav_signal_value}) {
            lv_obj_set_style_text_color(label, nav_palette.ink, 0);
            lv_obj_set_style_text_outline_stroke_width(label, 0, 0);
        }
        for(lv_obj_t *label : {ui.nav_speed_unit, ui.nav_remaining_caption,
                               ui.nav_limit_caption, ui.nav_speed_caption,
                               ui.nav_street}) {
            lv_obj_set_style_text_color(label, nav_palette.ink_dim, 0);
        }
        lv_obj_set_style_text_color(ui.nav_compass_label,
            (style_value >> 2) == 3 ? lv_color_make(0x2B, 0xE4, 0xFF)
                                    : nav_palette.route, 0);
        layout_navigation_widgets();
        lv_obj_invalidate(ui.nav_map_surface);
        lv_obj_invalidate(ui.screen);
    }

    if(!nav_map_visible) {
        nav_map_visible = true;
        lv_obj_invalidate(ui.nav_map_surface);
    }
    for(std::uint8_t i = 0; i < 3; ++i) {
        if(ui.nav_road_name_labels[i])
            lv_obj_add_flag(ui.nav_road_name_labels[i], LV_OBJ_FLAG_HIDDEN);
    }
    lv_obj_add_flag(ui.nav_unit, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(ui.nav_unit_shadow, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(ui.nav_distance_shadow, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(ui.nav_pixel_grid, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(ui.nav_progress, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(ui.nav_compass_ring, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(ui.nav_status, LV_OBJ_FLAG_HIDDEN);
    const int layout = style_value & 3;
    const bool content = ui.navigation_has_guidance;
    lv_obj_set_flag(ui.nav_street, LV_OBJ_FLAG_HIDDEN, !content || layout == 3);
    lv_obj_set_flag(ui.nav_remaining_caption, LV_OBJ_FLAG_HIDDEN,
                    !content || layout == 0);
    lv_obj_set_flag(ui.nav_limit_caption, LV_OBJ_FLAG_HIDDEN,
                    !content || layout != 3);
    lv_obj_set_flag(ui.nav_speed_caption, LV_OBJ_FLAG_HIDDEN,
                    !content || layout != 3);
    lv_obj_set_flag(ui.nav_compass_label, LV_OBJ_FLAG_HIDDEN, !content);
}

// Horizontal start and arrow-centred midpoint (design units) for the distance
// readout. The midpoint keeps the digits on the same horizontal line as the
// glyph even when the arrow is tall, short or angled.
struct DistanceAnchor {
    int x;
    double center_y;
};

DistanceAnchor distance_anchor(moto_maneuver_t maneuver) {
    switch(maneuver) {
        case MOTO_MANEUVER_LEFT: return {176, 83.0};
        case MOTO_MANEUVER_RIGHT: return {176, 83.0};
        case MOTO_MANEUVER_SLIGHT_LEFT: return {174, 74.0};
        case MOTO_MANEUVER_SLIGHT_RIGHT: return {186, 74.0};
        case MOTO_MANEUVER_ARRIVE: return {174, 88.0};
        case MOTO_MANEUVER_UTURN: return {176, 94.0};
        case MOTO_MANEUVER_ROUNDABOUT: return {176, 100.0};
        case MOTO_MANEUVER_STRAIGHT: return {152, 57.4};
        default: return {176, 83.0};
    }
}

// montserrat_48 is the largest bundled face. The vertical scale sets the digit
// cap height to the glyph's drawn height; the horizontal scale keeps the
// readout narrow enough to sit beside the arrow.
constexpr int kDistanceFontScale = 580;
constexpr int kDistanceFontScaleX = 384;
// Half the digit cap height in design units, used to place the "m" baseline.
constexpr double kDistanceHalfHeight = 32.3;
constexpr int kUnitFontScale = 389;
constexpr double kUnitBaselineOffset = 21.1;

// The progress arm is a full-canvas object, so lv_obj_invalidate() would mark
// every layer beneath it dirty and turn a one-degree change into a full-screen
// repaint. Touch only the annulus sector that actually changed.
void invalidate_progress_sweep(int from_percent, int to_percent) {
    if(ui.nav_progress == nullptr) return;
    if(to_percent <= from_percent || to_percent - from_percent > 40) {
        lv_obj_invalidate(ui.nav_progress);
        return;
    }
    const int center_x = px(180.0);
    const int center_y = px(180.0);
    const int radius = MOTO_UI_CANVAS_WIDTH / 2 - 10;
    const int pad = static_cast<int>(px(7.0)) + px(4.0);
    const auto angle_of = [](int percent) {
        return 270.0F - static_cast<float>(percent) * 1.4F;
    };
    const float begin_deg = angle_of(to_percent);
    const float end_deg = angle_of(from_percent);
    constexpr float step_deg = 4.0F;
    for(float angle = begin_deg; angle < end_deg + 0.01F; angle += step_deg) {
        const float radians = angle * static_cast<float>(kPi) / 180.0F;
        const int x = static_cast<int>(
            center_x + std::cos(radians) * radius);
        const int y = static_cast<int>(
            center_y + std::sin(radians) * radius);
        lv_area_t rect{x - pad, y - pad, x + pad, y + pad};
        lv_obj_invalidate_area(ui.nav_progress, &rect);
    }
}

void update_navigation(const moto_ui_state_t *state) {
    ui.follow_target = moto::ui::follow_view(*state);
    ui.moving_fix = state->moving_fix;
    update_building_geometry(state);
    update_road_geometry(state);
    update_route_geometry(state);
    update_maneuver(state->maneuver);
    update_nav_status(state);
    update_guidance(state);
    update_nav_compass(state->heading_deg);

    // Never suggest "go straight for 0 m" while there is no route. Waiting is
    // a connection state, not actionable navigation guidance.
    const bool has_guidance = ui.demo_active ||
                              state->mode == MOTO_UI_ARRIVED ||
                              state->route_point_count >= 2;
    ui.navigation_has_guidance = has_guidance;
    // No route guidance => nothing to report: hide the traffic-light countdown
    // ring and lane panel so their backgrounds don't linger with no data.
    if(!has_guidance) {
        lv_obj_add_flag(ui.nav_signal_ring, LV_OBJ_FLAG_HIDDEN);
        lv_obj_add_flag(ui.nav_lane_panel, LV_OBJ_FLAG_HIDDEN);
    }
    ui.navigation_route_request_in_flight =
        state->route_request_in_flight != 0;
    set_navigation_guidance_visible(has_guidance);
    // A phone-side style change wins over the touch double-tap override, but
    // the override stays active between phone changes.
    {
        static int last_state_style = -1;
        const int state_style = static_cast<int>(state->nav_style);
        if(state_style != last_state_style) {
            last_state_style = state_style;
            nav_style_override = -1;
        }
    }
    const moto_nav_style_t style = effective_navigation_style(
        nav_style_override >= 0
            ? static_cast<moto_nav_style_t>(nav_style_override)
            : state->nav_style);
    apply_navigation_theme(style, state->night_mode);
    refresh_lifecycle();
    if(!has_guidance) return;

    char value[24];
    if(state->distance_to_maneuver_m >= 1000) {
        std::snprintf(value, sizeof(value), "%.1f km",
                      state->distance_to_maneuver_m / 1000.0);
    } else {
        std::snprintf(value, sizeof(value), "%u m",
                      static_cast<unsigned>(state->distance_to_maneuver_m));
    }
    if(state->mode == MOTO_UI_ARRIVED) std::snprintf(value, sizeof(value), "0 m");
    if(std::strcmp(lv_label_get_text(ui.nav_distance), value) != 0) {
        lv_label_set_text(ui.nav_distance, value);
    }

    // The progress object spans the whole canvas, so invalidating it repaints
    // every layer beneath. Only do that when the arc actually changed;
    // unconditional invalidation here pinned the renderer to ~10 fps.
    const std::uint8_t progress_percent = static_cast<std::uint8_t>(
        std::min<int>(100, state->route_progress_percent));
    const lv_color_t progress_color = traffic_color(state->traffic);
    const bool progress_color_changed =
        !lv_color_eq(progress_color, ui.nav_progress_color);
    if(progress_percent != ui.nav_progress_percent || progress_color_changed) {
        const int previous_percent = ui.nav_progress_percent;
        ui.nav_progress_percent = progress_percent;
        ui.nav_progress_color = progress_color;
        if(progress_color_changed) {
            lv_obj_invalidate(ui.nav_progress);
        } else {
            invalidate_progress_sweep(previous_percent, progress_percent);
        }
    }

#if defined(ESP_PLATFORM) && defined(MOTO_UI_PROFILE)
    ++prof_frames;
    const std::int64_t now_prof = prof_now();
    if(prof_last_log == 0) prof_last_log = now_prof;
    if(now_prof - prof_last_log > 5'000'000) {
        std::printf("ui prof: page %d map %llu ms, man %llu, prog %llu, compass %llu, set %llu, raster %llu ms/%lu, frames %u\n",
                    static_cast<int>(ui.page),
                    static_cast<unsigned long long>(prof_us[0] / 1000),
                    static_cast<unsigned long long>(prof_us[1] / 1000),
                    static_cast<unsigned long long>(prof_us[3] / 1000),
                    static_cast<unsigned long long>(prof_us[5] / 1000),
                    static_cast<unsigned long long>(prof_us[6] / 1000),
                    static_cast<unsigned long long>(prof_us[4] / 1000),
                    static_cast<unsigned long>(prof_map_renders),
                    static_cast<unsigned>(prof_frames));
        std::memset(prof_us, 0, sizeof(prof_us));
        prof_frames = 0;
        prof_map_renders = 0;
        prof_last_log = now_prof;
    }
#endif

    if(state->speed_limit_kph > 0) {
        char limit[8];
        std::snprintf(limit, sizeof(limit), "%u",
                      static_cast<unsigned>(state->speed_limit_kph));
        if(std::strcmp(lv_label_get_text(ui.nav_limit_value), limit) != 0) {
            lv_label_set_text(ui.nav_limit_value, limit);
            lv_obj_update_layout(ui.nav_limit_value);
            lv_obj_set_style_transform_pivot_x(
                ui.nav_limit_value, lv_obj_get_width(ui.nav_limit_value) / 2, 0);
            lv_obj_set_style_transform_pivot_y(
                ui.nav_limit_value, lv_obj_get_height(ui.nav_limit_value) / 2, 0);
            lv_obj_center(ui.nav_limit_value);
        }
        lv_obj_remove_flag(ui.nav_limit, LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_add_flag(ui.nav_limit, LV_OBJ_FLAG_HIDDEN);
    }

    char speed[8];
    std::snprintf(speed, sizeof(speed), "%u",
                  static_cast<unsigned>(state->speed_kph));
    if(std::strcmp(lv_label_get_text(ui.nav_speed), speed) != 0) {
        lv_label_set_text(ui.nav_speed, speed);
        const NavLayoutSpec spec = navigation_layout();
        align_nav_label(ui.nav_speed, spec.speed_x, spec.speed_y, spec.speed_scale);
    }

    // Overspeed warning: paint the speed readout red above the posted limit.
    // apply_navigation_theme() only resets the colour on a style change, so
    // re-evaluating here every frame keeps it correct; the equality guard keeps
    // redundant style refreshes off the hot path.
    const bool overspeed = state->speed_limit_kph > 0 &&
                           state->speed_kph > state->speed_limit_kph;
    const lv_color_t speed_ink = overspeed
        ? lv_color_make(0xE0, 0x31, 0x31)
        : nav_palette.ink;
    if(!lv_color_eq(lv_obj_get_style_text_color(ui.nav_speed, LV_PART_MAIN),
                    speed_ink)) {
        lv_obj_set_style_text_color(ui.nav_speed, speed_ink, 0);
    }

    const char *road =
        state->road_name != nullptr && state->road_name[0] != '\0'
            ? state->road_name
            : (state->next_road_name != nullptr ? state->next_road_name : "");
    char street[96];
    std::snprintf(street, sizeof(street), "%s", road);
    if((nav_style_effective & 3) == 1 && road[0] != '\0') {
        const char *action = "直行";
        switch(state->maneuver) {
            case MOTO_MANEUVER_LEFT: action = "左转"; break;
            case MOTO_MANEUVER_RIGHT: action = "右转"; break;
            case MOTO_MANEUVER_SLIGHT_LEFT: action = "左偏"; break;
            case MOTO_MANEUVER_SLIGHT_RIGHT: action = "右偏"; break;
            case MOTO_MANEUVER_UTURN: action = "掉头"; break;
            case MOTO_MANEUVER_ROUNDABOUT: action = "环岛"; break;
            case MOTO_MANEUVER_ARRIVE: action = "到达"; break;
            default: break;
        }
        std::snprintf(street, sizeof(street), "%s · %s", road, action);
    }
    if(std::strcmp(lv_label_get_text(ui.nav_street), street) != 0) {
        lv_label_set_text(ui.nav_street, street);
    }

    char time_text[16] = "--";
    if(state->remaining_time_s > 0) {
        // Same rounding as the phone: nearest minute, at least one minute.
        const std::uint32_t minutes = std::max<std::uint32_t>(
            1U, (state->remaining_time_s + 30U) / 60U);
        if(minutes >= 60U) {
            std::snprintf(time_text, sizeof(time_text), "%u时%02u分",
                          static_cast<unsigned>(minutes / 60U),
                          static_cast<unsigned>(minutes % 60U));
        } else {
            std::snprintf(time_text, sizeof(time_text), "%u 分钟",
                          static_cast<unsigned>(minutes));
        }
    }
    if(std::strcmp(lv_label_get_text(ui.nav_remaining), time_text) != 0) {
        lv_label_set_text(ui.nav_remaining, time_text);
        const NavLayoutSpec spec = navigation_layout();
        align_nav_label(ui.nav_remaining, spec.remaining_x, spec.remaining_y,
                        spec.remaining_scale);
    }
}

void update_speedometer(const moto_ui_state_t *state) {
    char value[8];
    std::snprintf(value, sizeof(value), "%u",
                  static_cast<unsigned>(state->speed_kph));
    // Runs at 40 Hz: re-setting the same text, or the identical active tick
    // set, still dirties the widgets, so compare first.
    if(std::strcmp(lv_label_get_text(ui.speed_value), value) != 0) {
        lv_label_set_text(ui.speed_value, value);
        lv_obj_align(ui.speed_value, LV_ALIGN_CENTER, 0, px(-10));
    }
    lv_arc_set_value(ui.speed_arc, std::min<int>(160, state->speed_kph));
    unsigned active_ticks = 0;
    while(active_ticks < kSpeedTickCount &&
          state->speed_kph >= active_ticks * 10U) {
        ++active_ticks;
    }
    static unsigned shown_ticks = ~0U;
    if(active_ticks != shown_ticks) {
        shown_ticks = active_ticks;
        for(int i = 0; i < kSpeedTickCount; ++i) {
            lv_obj_set_style_line_color(
                ui.speed_ticks[i], i < static_cast<int>(active_ticks) ? kWhite
                                                                     : kGraphite,
                0);
        }
    }
}

void update_compass(const moto_ui_state_t *state) {
    char heading[12];
    std::snprintf(heading, sizeof(heading), "%03u°",
                  static_cast<unsigned>(state->heading_deg));
    lv_label_set_text(ui.compass_heading, heading);
    lv_label_set_text(ui.compass_cardinal, cardinal_name(state->heading_deg));
    char speed[20];
    std::snprintf(speed, sizeof(speed), "%u km/h",
                  static_cast<unsigned>(state->speed_kph));
    lv_label_set_text(ui.compass_speed, speed);

    const double heading_rad = state->heading_deg * kPi / 180.0;
    for(int i = 0; i < kCompassTickCount; ++i) {
        const double angle = i * 15.0 * kPi / 180.0 - heading_rad;
        const double inner = px(i % 3 == 0 ? 138.0 : 145.0);
        const double outer_x = px(180.0) + std::sin(angle) * px(154.0);
        const double outer_y = px(180.0) - std::cos(angle) * px(154.0);
        const double inner_x = px(180.0) + std::sin(angle) * inner;
        const double inner_y = px(180.0) - std::cos(angle) * inner;
        // Bound each tick to its own line; a full-face line object is redrawn
        // once per render chunk whenever any band elsewhere is invalidated.
        const int origin_x = static_cast<int>(
            std::floor(std::fmin(outer_x, inner_x))) - 3;
        const int origin_y = static_cast<int>(
            std::floor(std::fmin(outer_y, inner_y))) - 3;
        lv_obj_set_pos(ui.compass_ticks[i], origin_x, origin_y);
        lv_obj_set_size(ui.compass_ticks[i],
                        static_cast<int>(std::ceil(
                            std::fmax(outer_x, inner_x))) - origin_x + 4,
                        static_cast<int>(std::ceil(
                            std::fmax(outer_y, inner_y))) - origin_y + 4);
        ui.compass_tick_points[i][0] = {
            static_cast<lv_value_precise_t>(outer_x - origin_x),
            static_cast<lv_value_precise_t>(outer_y - origin_y),
        };
        ui.compass_tick_points[i][1] = {
            static_cast<lv_value_precise_t>(inner_x - origin_x),
            static_cast<lv_value_precise_t>(inner_y - origin_y),
        };
        lv_line_set_points_mutable(ui.compass_ticks[i],
                                   ui.compass_tick_points[i], 2);
        lv_obj_set_style_line_color(ui.compass_ticks[i], i == 0 ? kAmber : kQuiet, 0);
    }

    static const double bearings[4] = {0.0, 90.0, 180.0, 270.0};
    static const char *letters[4] = {"N", "E", "S", "W"};
    for(int i = 0; i < 4; ++i) {
        const double angle = bearings[i] * kPi / 180.0 - heading_rad;
        const int x = static_cast<int>(px(180.0) + std::sin(angle) * px(112.0));
        const int y = static_cast<int>(px(180.0) - std::cos(angle) * px(112.0));
        lv_label_set_text(ui.compass_letters[i], letters[i]);
        lv_obj_set_pos(ui.compass_letters[i], x - px(14), y - px(10));
        lv_obj_set_style_text_color(ui.compass_letters[i], i == 0 ? kAmber : kQuiet, 0);
    }
}

void update_music_view() {
    lv_label_set_text(ui.music_source, ui.music.connected ? ui.music_source_text : "PHONE NOT CONNECTED");
    lv_label_set_text(ui.music_title, ui.music.connected ? ui.music_title_text : "");
    lv_label_set_text(ui.music_artist, ui.music.connected ? ui.music_artist_text : "");
    lv_label_set_text(ui.music_button_labels[1], ui.music.playing ? "II" : ">");
    lv_label_set_text(ui.music_button_labels[3], ui.music.liked ? "SENT" : "LIKE");
    if(ui.music.connected && ui.music.like_available) {
        lv_obj_remove_flag(ui.music_buttons[3], LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_add_flag(ui.music_buttons[3], LV_OBJ_FLAG_HIDDEN);
    }
    for(int i = 0; i < 3; ++i) lv_obj_set_flag(ui.music_buttons[i], LV_OBJ_FLAG_HIDDEN, !ui.music.connected);
}

void music_button_event(lv_event_t *event) {
    if(ui.page_swiped || !ui.music.connected) return;
    const auto command = static_cast<moto_music_command_t>(
        reinterpret_cast<std::intptr_t>(lv_event_get_user_data(event)));
    if(command == MOTO_MUSIC_TOGGLE_PLAYBACK) {
        ui.music.playing = ui.music.playing == 0;
    } else if(command == MOTO_MUSIC_LIKE && ui.music.like_available) {
        ui.music.liked = 1;
    }
    update_music_view();
    if(ui.music_callback != nullptr) ui.music_callback(command, ui.music_callback_context);
}

void set_camera_label(lv_obj_t *label, const char *text) {
    if(std::strcmp(lv_label_get_text(label), text) != 0) lv_label_set_text(label, text);
}

void update_camera_view(bool expired = false) {
    const auto phase = expired ? MOTO_CAMERA_DISCONNECTED : ui.camera.phase;
    const char *status = "DISCONNECTED";
    auto color = kSoft;
    bool start = false;
    bool stop = false;
    switch(phase) {
        case MOTO_CAMERA_DISCONNECTED: break;
        case MOTO_CAMERA_CONNECTING: status = "CONNECTING"; break;
        case MOTO_CAMERA_UNAVAILABLE: status = "UNAVAILABLE"; color = kAmber; break;
        case MOTO_CAMERA_IDLE: status = "READY"; start = true; break;
        case MOTO_CAMERA_RECORDING: status = "RECORDING"; color = kRed; stop = true; break;
        case MOTO_CAMERA_STARTING: status = "STARTING"; break;
        case MOTO_CAMERA_STOPPING: status = "STOPPING"; break;
        case MOTO_CAMERA_START_FAILED: status = "START FAILED"; color = kAmber; start = true; break;
        case MOTO_CAMERA_STOP_FAILED: status = "STOP FAILED"; color = kRed; stop = true; break;
        case MOTO_CAMERA_STATUS_UNKNOWN: status = "STATUS UNKNOWN"; color = kAmber; start = stop = true; break;
        case MOTO_CAMERA_IDLE_FROM_COMMAND: status = "LAST: STOPPED"; color = kAmber; start = stop = true; break;
        case MOTO_CAMERA_RECORDING_FROM_COMMAND: status = "LAST: STARTED"; color = kAmber; start = stop = true; break;
        case MOTO_CAMERA_PRE_RECORDING: status = "PRE-REC"; color = kAmber; start = true; break;
    }
    // A pending stop preserves the last confirmed indicator until camera telemetry changes.
    if(phase != MOTO_CAMERA_STOPPING) {
        const bool recording = phase == MOTO_CAMERA_RECORDING || phase == MOTO_CAMERA_STOP_FAILED;
        lv_obj_set_flag(ui.recording_dot, LV_OBJ_FLAG_HIDDEN, !recording);
    }
    set_camera_label(ui.camera_name, ui.camera_name_text[0] ? ui.camera_name_text : "Camera");
    if(std::strcmp(lv_label_get_text(ui.camera_status), status) != 0) {
        lv_label_set_text(ui.camera_status, status);
        lv_obj_set_style_text_color(ui.camera_status, color, 0);
    }

    char time[24] = "--:--";
    const auto seconds = ui.camera.elapsed_seconds;
    if(!expired && seconds != UINT32_MAX) {
        const auto hours = static_cast<unsigned>(seconds / 3600U);
        const auto minutes = static_cast<unsigned>((seconds / 60U) % 60U);
        const auto remainder = static_cast<unsigned>(seconds % 60U);
        if(hours != 0U) std::snprintf(time, sizeof(time), "%u:%02u:%02u", hours, minutes, remainder);
        else std::snprintf(time, sizeof(time), "%02u:%02u", minutes, remainder);
    }
    set_camera_label(ui.camera_time, time);

    char battery[24] = "CAMERA  --%";
    if(!expired && ui.camera.battery_percent >= 0) {
        std::snprintf(battery, sizeof(battery), "CAMERA  %d%%", ui.camera.battery_percent);
    }
    set_camera_label(ui.camera_battery, battery);
    for(int i = 0; i < 2; ++i) {
        lv_obj_t *button = ui.camera_buttons[i];
        if(i == 0 ? start : stop) {
            const bool two_buttons = start && stop;
            lv_obj_set_width(button, px(two_buttons ? 96 : 180));
            lv_obj_align(button, LV_ALIGN_TOP_MID, px(two_buttons ? (i == 0 ? -53 : 53) : 0), px(246));
            lv_obj_remove_flag(button, LV_OBJ_FLAG_HIDDEN);
        } else {
            lv_obj_add_flag(button, LV_OBJ_FLAG_HIDDEN);
        }
    }
}

void expire_camera_status(lv_timer_t *timer) {
    lv_timer_pause(timer);
    update_camera_view(true);
}

void camera_button_event(lv_event_t *event) {
    if(ui.page_swiped || !ui.camera_page_enabled || ui.page != MOTO_UI_PAGE_CAMERA || !ui.camera_callback ||
       lv_tick_elaps(ui.camera_received_ms) >= kCameraStatusLifetimeMs) return;
    const bool start = lv_event_get_target_obj(event) == ui.camera_buttons[0];
    if(ui.camera_callback(start, ui.camera.token, ui.camera_callback_context)) {
        ui.camera.phase = start ? MOTO_CAMERA_STARTING : MOTO_CAMERA_STOPPING;
        update_camera_view();
    }
}

void create_page_dots() {
    for(int i = 0; i < MOTO_UI_PAGE_COUNT; ++i) {
        ui.page_dots[i] = lv_obj_create(ui.screen);
        lv_obj_add_flag(ui.page_dots[i], LV_OBJ_FLAG_HIDDEN);
        lv_obj_remove_style_all(ui.page_dots[i]);
        lv_obj_set_size(ui.page_dots[i], px(5), px(5));
        lv_obj_set_y(ui.page_dots[i], px(337));
        lv_obj_set_style_bg_opa(ui.page_dots[i], LV_OPA_COVER, 0);
        lv_obj_set_style_radius(ui.page_dots[i], px(3), 0);
        lv_obj_clear_flag(ui.page_dots[i], LV_OBJ_FLAG_CLICKABLE);
    }
    ui.page_dots_timer = lv_timer_create(hide_page_dots,
                                         kPageDotsVisibleMs, nullptr);
    update_page_dots();
    reveal_page_dots();
}

void create_navigation_page() {
    lv_obj_t *const main_page = ui.pages[MOTO_UI_PAGE_NAVIGATION];
    // Every visible widget is parented to the compositor's overlay display.
    // Only the transparent touch layer stays on the panel-attached page, so
    // swipes, the style double-tap and pinch zoom keep working.
    lv_obj_t *const page =
        compositor_init() ? compositor.overlay_root : main_page;
    ui.nav_map = make_layer(main_page);
    lv_obj_add_flag(ui.nav_map, LV_OBJ_FLAG_GESTURE_BUBBLE);
    install_map_touch(ui.nav_map);

    // One surface renders footprints, streets and the route. Keeping them in a
    // single object avoids per-polyline layout/style overhead on every frame.
    ui.nav_map_surface = lv_obj_create(ui.nav_map);
    lv_obj_remove_style_all(ui.nav_map_surface);
    lv_obj_set_size(ui.nav_map_surface, MOTO_UI_CANVAS_WIDTH,
                    MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_pos(ui.nav_map_surface, 0, 0);
    lv_obj_clear_flag(ui.nav_map_surface, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_clear_flag(ui.nav_map_surface, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_event_cb(ui.nav_map_surface, draw_map_surface,
                        LV_EVENT_DRAW_MAIN, nullptr);
    if(page != main_page) {
        // The compositor rasterises the map itself.
        lv_obj_add_flag(ui.nav_map_surface, LV_OBJ_FLAG_HIDDEN);
    }
    ui.nav_route_motion_timer = lv_timer_create(route_motion_tick,
                                                 kRouteMotionFrameMs,
                                                 nullptr);

    // Street-name labels sit above the roads but below the route marker.
    for(std::uint8_t i = 0; i < 3; ++i) {
        ui.nav_road_name_labels[i] =
            make_label(page, &moto_font_road_24, kWhite, "");
        lv_obj_set_style_text_opa(ui.nav_road_name_labels[i], LV_OPA_80, 0);
        lv_obj_add_flag(ui.nav_road_name_labels[i], LV_OBJ_FLAG_HIDDEN);
        lv_obj_clear_flag(ui.nav_road_name_labels[i], LV_OBJ_FLAG_CLICKABLE);
    }

    ui.nav_marker = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_marker);
    lv_obj_set_size(ui.nav_marker, px(26), px(29));
    lv_obj_set_style_transform_pivot_x(ui.nav_marker, px(13), 0);
    lv_obj_set_style_transform_pivot_y(
        ui.nav_marker, static_cast<int>(px(14.5)), 0);
    // Top-left so the marker centre sits at px(196) (see apply_map_view).
    lv_obj_set_pos(ui.nav_marker, px(167), static_cast<int>(px(181.5)));
    lv_obj_clear_flag(ui.nav_marker, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_event_cb(ui.nav_marker, draw_vehicle_marker,
                        LV_EVENT_DRAW_MAIN_END, nullptr);

    ui.nav_pixel_grid = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_pixel_grid);
    lv_obj_set_size(ui.nav_pixel_grid, MOTO_UI_CANVAS_WIDTH,
                    MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_pos(ui.nav_pixel_grid, 0, 0);
    lv_obj_clear_flag(ui.nav_pixel_grid, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_clear_flag(ui.nav_pixel_grid, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_event_cb(ui.nav_pixel_grid, draw_pixel_grid,
                        LV_EVENT_DRAW_MAIN_END, nullptr);
    lv_obj_add_flag(ui.nav_pixel_grid, LV_OBJ_FLAG_HIDDEN);

    // Static capsules, separators, the HUD rim and the circular-map border.
    // This layer changes only when the style changes, never with map motion.
    ui.nav_chrome = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_chrome);
    lv_obj_set_size(ui.nav_chrome, MOTO_UI_CANVAS_WIDTH, MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_pos(ui.nav_chrome, 0, 0);
    lv_obj_clear_flag(ui.nav_chrome, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_clear_flag(ui.nav_chrome, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_event_cb(ui.nav_chrome, draw_navigation_chrome,
                        LV_EVENT_DRAW_MAIN_END, nullptr);

    ui.nav_status = make_label(page, &lv_font_montserrat_16, kAmber, "");
    lv_obj_set_width(ui.nav_status, px(220));
    lv_obj_set_style_text_align(ui.nav_status, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_align(ui.nav_status, LV_ALIGN_TOP_MID, 0, px(16));

    // Navigation instructions sit directly over the edge-to-edge map. Only
    // the icon, glyphs and progress stroke cover underlying map pixels.
    ui.nav_maneuver = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_maneuver);
    lv_obj_set_size(ui.nav_maneuver, px(140), px(134));
    lv_obj_set_pos(ui.nav_maneuver, px(59), px(18));
    lv_obj_clear_flag(ui.nav_maneuver, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_event_cb(ui.nav_maneuver, draw_maneuver_icon,
                        LV_EVENT_DRAW_MAIN_END, nullptr);

    // Soft offset copy behind the hero digits. Text is kept in sync with the
    // main label, unlike the old unconditional "300" placeholder.
    ui.nav_distance_shadow =
        make_label(page, &moto_font_distance_102, kBlack, "300");
    lv_obj_set_style_text_letter_space(ui.nav_distance_shadow, -10, 0);
    lv_obj_set_style_text_opa(ui.nav_distance_shadow,
                              static_cast<lv_opa_t>(105), 0);
    ui.nav_unit_shadow = make_label(page, &moto_font_unit_30, kBlack, "m");
    lv_obj_set_style_text_opa(ui.nav_unit_shadow,
                              static_cast<lv_opa_t>(105), 0);

    ui.nav_distance = make_label(page, &moto_font_distance_102, kWhite, "300");
    lv_obj_set_style_text_letter_space(ui.nav_distance, -10, 0);
    lv_obj_set_style_text_outline_stroke_color(ui.nav_distance, kBlack, 0);
    lv_obj_set_style_text_outline_stroke_width(ui.nav_distance, 0, 0);
    lv_obj_set_style_text_outline_stroke_opa(ui.nav_distance, LV_OPA_COVER, 0);
    ui.nav_unit = make_label(page, &moto_font_unit_30, kWhite, "m");

    lv_obj_set_style_text_outline_stroke_color(ui.nav_unit, kBlack, 0);
    lv_obj_set_style_text_outline_stroke_width(ui.nav_unit, 0, 0);
    lv_obj_set_style_text_outline_stroke_opa(ui.nav_unit, LV_OPA_COVER, 0);

    // Circular speed gauge on the lower left, mirroring the phone's speed.
    ui.nav_speed_gauge = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_speed_gauge);
    lv_obj_set_size(ui.nav_speed_gauge, px(47), px(47));
    lv_obj_set_pos(ui.nav_speed_gauge, px(43.5), px(196.5));
    lv_obj_set_style_radius(ui.nav_speed_gauge, LV_RADIUS_CIRCLE, 0);
    lv_obj_set_style_bg_color(ui.nav_speed_gauge, kBlack, 0);
    lv_obj_set_style_bg_opa(ui.nav_speed_gauge, LV_OPA_50, 0);
    lv_obj_set_style_border_color(ui.nav_speed_gauge, kWhite, 0);
    lv_obj_set_style_border_opa(ui.nav_speed_gauge, LV_OPA_80, 0);
    lv_obj_set_style_border_width(ui.nav_speed_gauge, px(2), 0);
    lv_obj_set_style_pad_all(ui.nav_speed_gauge, 0, 0);
    lv_obj_clear_flag(ui.nav_speed_gauge, LV_OBJ_FLAG_CLICKABLE);
    ui.nav_speed = make_label(ui.nav_speed_gauge, &lv_font_montserrat_28,
                              kWhite, "0");
    lv_obj_align(ui.nav_speed, LV_ALIGN_CENTER, 0, px(-6));
    ui.nav_speed_unit = make_label(ui.nav_speed_gauge, &lv_font_montserrat_16,
                                   kWhite, "km/h");
    lv_obj_align(ui.nav_speed_unit, LV_ALIGN_CENTER, 0, px(10));
    lv_obj_set_style_transform_scale(ui.nav_speed_unit, 128, 0);
    lv_obj_set_style_transform_pivot_x(ui.nav_speed_unit, 14, 0);
    lv_obj_set_style_transform_pivot_y(ui.nav_speed_unit, 9, 0);
    ui.nav_speed_caption = make_label(page, ensure_nav_cjk_font(), kQuiet, "车速");
    lv_obj_add_flag(ui.nav_speed_caption, LV_OBJ_FLAG_HIDDEN);

    // Street name above the remaining-time capsule.
    ui.nav_street = make_label(page, &moto_font_road_24, kWhite, "");
    lv_obj_align(ui.nav_street, LV_ALIGN_TOP_MID, 0, px(272));
    lv_obj_set_style_text_opa(ui.nav_street, LV_OPA_COVER, 0);
    lv_obj_update_layout(ui.nav_street);
    lv_obj_set_style_transform_pivot_x(
        ui.nav_street, lv_obj_get_width(ui.nav_street) / 2, 0);
    lv_obj_set_style_transform_pivot_y(ui.nav_street, 0, 0);
    lv_obj_set_style_transform_scale(ui.nav_street, 300, 0);

    // Remaining time + distance capsule.
    ui.nav_remaining_panel = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_remaining_panel);
    lv_obj_set_size(ui.nav_remaining_panel, px(178), px(32));
    lv_obj_set_pos(ui.nav_remaining_panel, px(91), px(304));
    lv_obj_set_style_radius(ui.nav_remaining_panel, px(16), 0);
    lv_obj_set_style_bg_color(ui.nav_remaining_panel, lv_color_white(), 0);
    lv_obj_set_style_bg_opa(ui.nav_remaining_panel, LV_OPA_20, 0);
    lv_obj_set_style_border_width(ui.nav_remaining_panel, px(1), 0);
    lv_obj_set_style_border_color(ui.nav_remaining_panel, lv_color_white(), 0);
    lv_obj_set_style_border_opa(ui.nav_remaining_panel, LV_OPA_30, 0);
    lv_obj_set_style_pad_all(ui.nav_remaining_panel, 0, 0);
    lv_obj_clear_flag(ui.nav_remaining_panel, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_flag(ui.nav_remaining_panel, LV_OBJ_FLAG_OVERFLOW_VISIBLE);
    ui.nav_remaining = make_label(ui.nav_remaining_panel, &moto_font_road_24,
                                  kWhite, "--");
    lv_obj_center(ui.nav_remaining);
    lv_obj_update_layout(ui.nav_remaining);
    lv_obj_set_style_transform_pivot_x(
        ui.nav_remaining, lv_obj_get_width(ui.nav_remaining) / 2, 0);
    lv_obj_set_style_transform_pivot_y(
        ui.nav_remaining, lv_obj_get_height(ui.nav_remaining) / 2, 0);
    // 24 px is the largest CJK bitmap shipped; scale it up a little instead of
    // bundling another multi-megabyte font.
    lv_obj_set_style_transform_scale(ui.nav_remaining, 300, 0);
    ui.nav_remaining_caption =
        make_label(page, ensure_nav_cjk_font(), kQuiet, "剩余");
    lv_obj_add_flag(ui.nav_remaining_caption, LV_OBJ_FLAG_HIDDEN);

    ui.nav_limit = lv_obj_create(page);
    lv_obj_set_size(ui.nav_limit, px(47), px(47));
    // Same outer size and centre as the phone's limit sign (design 293,220).
    lv_obj_set_pos(ui.nav_limit, px(269.5), px(196.5));
    lv_obj_set_style_radius(ui.nav_limit, LV_RADIUS_CIRCLE, 0);
    lv_obj_set_style_bg_color(ui.nav_limit, kWhite, 0);
    lv_obj_set_style_bg_opa(ui.nav_limit, LV_OPA_COVER, 0);
    lv_obj_set_style_border_color(
        ui.nav_limit, LV_COLOR_MAKE(0xE8, 0x33, 0x2B), 0);
    lv_obj_set_style_border_width(ui.nav_limit, px(5), 0);
    lv_obj_set_style_pad_all(ui.nav_limit, 0, 0);
    lv_obj_clear_flag(ui.nav_limit, LV_OBJ_FLAG_CLICKABLE);
    ui.nav_limit_value = make_label(ui.nav_limit, &lv_font_montserrat_20,
                                    kBlack, "70");
    lv_obj_center(ui.nav_limit_value);
    ui.nav_limit_caption = make_label(page, ensure_nav_cjk_font(), kQuiet, "限速");
    lv_obj_add_flag(ui.nav_limit_caption, LV_OBJ_FLAG_HIDDEN);

    // Edge-hugging progress ring, drawn by hand so the arc can run from the
    // 12 o'clock start down the left side of the display.
    ui.nav_progress = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_progress);
    lv_obj_set_size(ui.nav_progress, MOTO_UI_CANVAS_WIDTH,
                    MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_pos(ui.nav_progress, 0, 0);
    lv_obj_clear_flag(ui.nav_progress, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_clear_flag(ui.nav_progress, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_event_cb(ui.nav_progress, draw_nav_progress,
                        LV_EVENT_DRAW_MAIN_END, nullptr);
    ui.nav_progress_percent = 0;
    ui.nav_progress_color = kIce;
    lv_obj_add_flag(ui.nav_progress, LV_OBJ_FLAG_HIDDEN);

    // Junction guidance strip: up to five fixed 24x24 cells, centred on the
    // same horizontal line as the traffic-light countdown.
    ui.nav_lane_panel = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_lane_panel);
    lv_obj_set_size(ui.nav_lane_panel, MOTO_UI_CANVAS_WIDTH,
                    MOTO_UI_CANVAS_HEIGHT);
    lv_obj_set_pos(ui.nav_lane_panel, 0, 0);
    // Lane guidance floats directly on the map; no dark strip behind it.
    lv_obj_set_style_bg_opa(ui.nav_lane_panel, LV_OPA_TRANSP, 0);
    lv_obj_set_style_pad_all(ui.nav_lane_panel, 0, 0);
    lv_obj_clear_flag(ui.nav_lane_panel, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_clear_flag(ui.nav_lane_panel, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_event_cb(ui.nav_lane_panel, draw_lane_panel,
                        LV_EVENT_DRAW_MAIN_END, nullptr);
    lv_obj_add_flag(ui.nav_lane_panel, LV_OBJ_FLAG_HIDDEN);

    // Circular traffic-light countdown, level with the lane strip and above
    // the speed-limit sign.
    ui.nav_signal_ring = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_signal_ring);
    lv_obj_set_size(ui.nav_signal_ring, px(47), px(47));
    lv_obj_set_pos(ui.nav_signal_ring, px(306.5), px(130.5));
    lv_obj_set_style_radius(ui.nav_signal_ring, LV_RADIUS_CIRCLE, 0);
    lv_obj_set_style_bg_color(ui.nav_signal_ring, kBlack, 0);
    lv_obj_set_style_bg_opa(ui.nav_signal_ring, LV_OPA_50, 0);
    lv_obj_set_style_border_width(ui.nav_signal_ring, px(3.5), 0);
    lv_obj_set_style_border_color(ui.nav_signal_ring, kRed, 0);
    lv_obj_set_style_pad_all(ui.nav_signal_ring, 0, 0);
    lv_obj_clear_flag(ui.nav_signal_ring, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_event_cb(ui.nav_signal_ring, draw_signal_panel,
                        LV_EVENT_DRAW_MAIN_END, nullptr);
    lv_obj_add_flag(ui.nav_signal_ring, LV_OBJ_FLAG_HIDDEN);

    ui.nav_signal_value =
        make_label(ui.nav_signal_ring, &lv_font_montserrat_28, kWhite, "");
    lv_obj_center(ui.nav_signal_value);

    // Slim two-tone compass needle in the mirror position on the left, level
    // with the traffic-light countdown. It floats directly on the map.
    ui.nav_compass_ring = lv_obj_create(page);
    lv_obj_remove_style_all(ui.nav_compass_ring);
    lv_obj_set_size(ui.nav_compass_ring, px(44), px(70));
    lv_obj_set_pos(ui.nav_compass_ring, px(8), px(119));
    lv_obj_set_style_pad_all(ui.nav_compass_ring, 0, 0);
    lv_obj_clear_flag(ui.nav_compass_ring, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_clear_flag(ui.nav_compass_ring, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_event_cb(ui.nav_compass_ring, draw_nav_compass_needle,
                        LV_EVENT_DRAW_MAIN, nullptr);

    lv_obj_t *compass_dot = lv_obj_create(ui.nav_compass_ring);
    lv_obj_remove_style_all(compass_dot);
    lv_obj_set_size(compass_dot, px(5), px(5));
    lv_obj_set_style_radius(compass_dot, LV_RADIUS_CIRCLE, 0);
    lv_obj_set_style_bg_color(compass_dot, LV_COLOR_MAKE(0xD8, 0xD8, 0xD8), 0);
    lv_obj_set_style_bg_opa(compass_dot, LV_OPA_COVER, 0);
    lv_obj_clear_flag(compass_dot, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_center(compass_dot);
    update_nav_compass(0);
    ui.nav_compass_label = make_label(page, &lv_font_montserrat_16, kIce, "N");

    // Connection lifecycle overlay. The composition follows the same circular
    // safe area as the navigation instrument and intentionally uses one hero
    // symbol instead of a dashboard of technical status labels.
    ui.nav_lifecycle = make_layer(page);
    lv_obj_set_style_bg_color(ui.nav_lifecycle, kBlack, 0);
    lv_obj_set_style_bg_opa(ui.nav_lifecycle, LV_OPA_COVER, 0);
    lv_obj_add_flag(ui.nav_lifecycle, LV_OBJ_FLAG_EVENT_BUBBLE);
    lv_obj_add_flag(ui.nav_lifecycle, LV_OBJ_FLAG_GESTURE_BUBBLE);

    auto *brand = make_label(ui.nav_lifecycle, &lv_font_montserrat_20, kSoft, "roundDisplay");
    lv_obj_align(brand, LV_ALIGN_TOP_MID, 0, px(42));

    ui.nav_lifecycle_symbol = lv_obj_create(ui.nav_lifecycle);
    lv_obj_remove_style_all(ui.nav_lifecycle_symbol);
    lv_obj_set_size(ui.nav_lifecycle_symbol, px(150), px(150));
    lv_obj_align(ui.nav_lifecycle_symbol, LV_ALIGN_TOP_MID, 0, px(75));
    lv_obj_clear_flag(ui.nav_lifecycle_symbol, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_event_cb(ui.nav_lifecycle_symbol, draw_connection_symbol,
                        LV_EVENT_DRAW_MAIN_END, nullptr);

    ui.nav_lifecycle_title = make_label(
        ui.nav_lifecycle, &lv_font_montserrat_28, kWhite, "");
    lv_obj_set_width(ui.nav_lifecycle_title, px(310));
    lv_obj_set_style_text_align(ui.nav_lifecycle_title, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_align(ui.nav_lifecycle_title, LV_ALIGN_TOP_MID, 0, px(216));

    ui.nav_lifecycle_subtitle = make_label(
        ui.nav_lifecycle, &moto_font_nav_16, kSoft, "");
    lv_obj_set_width(ui.nav_lifecycle_subtitle, px(280));
    lv_obj_set_style_text_align(ui.nav_lifecycle_subtitle, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_align(ui.nav_lifecycle_subtitle, LV_ALIGN_TOP_MID, 0, px(255));

    ui.nav_lifecycle_timer = lv_timer_create(lifecycle_tick, 40, nullptr);
    ui.nav_success_timer = lv_timer_create(connection_success_timeout,
                                            kConnectionSuccessHoldMs,
                                            nullptr);
    lv_timer_pause(ui.nav_success_timer);
    apply_lifecycle_content(LifecycleVisual::PhoneOffline);
    ui.lifecycle_target = LifecycleVisual::PhoneOffline;
}

void create_speed_page() {
    lv_obj_t *page = ui.pages[MOTO_UI_PAGE_SPEED];
    lv_obj_t *title = make_label(page, &lv_font_montserrat_16, kQuiet, "SPEED");
    lv_obj_set_style_text_letter_space(title, px(4), 0);
    lv_obj_align(title, LV_ALIGN_TOP_MID, 0, px(48));

    ui.speed_arc = lv_arc_create(page);
    lv_obj_set_size(ui.speed_arc, px(312), px(312));
    lv_obj_center(ui.speed_arc);
    lv_arc_set_rotation(ui.speed_arc, 138);
    lv_arc_set_bg_angles(ui.speed_arc, 0, 264);
    lv_arc_set_range(ui.speed_arc, 0, 160);
    lv_obj_remove_style(ui.speed_arc, nullptr, LV_PART_KNOB);
    lv_obj_clear_flag(ui.speed_arc, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_set_style_arc_width(ui.speed_arc, px(5), LV_PART_MAIN);
    lv_obj_set_style_arc_color(ui.speed_arc, kGraphite, LV_PART_MAIN);
    lv_obj_set_style_arc_width(ui.speed_arc, px(7), LV_PART_INDICATOR);
    lv_obj_set_style_arc_color(ui.speed_arc, kIce, LV_PART_INDICATOR);

    for(int i = 0; i < kSpeedTickCount; ++i) {
        const double angle = (138.0 + i * (264.0 / (kSpeedTickCount - 1))) * kPi / 180.0;
        const double inner = px(i % 2 == 0 ? 132.0 : 136.0);
        const double outer_x = px(180.0) + std::cos(angle) * px(142.0);
        const double outer_y = px(180.0) + std::sin(angle) * px(142.0);
        const double inner_x = px(180.0) + std::cos(angle) * inner;
        const double inner_y = px(180.0) + std::sin(angle) * inner;
        ui.speed_ticks[i] = lv_line_create(page);
        // A full-face object would make every tick redraw once per render
        // chunk on every invalidated band. Bound each tick to its own line.
        const int origin_x = static_cast<int>(
            std::floor(std::fmin(outer_x, inner_x))) - 3;
        const int origin_y = static_cast<int>(
            std::floor(std::fmin(outer_y, inner_y))) - 3;
        lv_obj_set_pos(ui.speed_ticks[i], origin_x, origin_y);
        lv_obj_set_size(ui.speed_ticks[i],
                        static_cast<int>(std::ceil(
                            std::fmax(outer_x, inner_x))) - origin_x + 4,
                        static_cast<int>(std::ceil(
                            std::fmax(outer_y, inner_y))) - origin_y + 4);
        ui.speed_tick_points[i][0] = {
            static_cast<lv_value_precise_t>(outer_x - origin_x),
            static_cast<lv_value_precise_t>(outer_y - origin_y),
        };
        ui.speed_tick_points[i][1] = {
            static_cast<lv_value_precise_t>(inner_x - origin_x),
            static_cast<lv_value_precise_t>(inner_y - origin_y),
        };
        lv_line_set_points_mutable(ui.speed_ticks[i], ui.speed_tick_points[i], 2);
        lv_obj_set_style_line_width(ui.speed_ticks[i], px(i % 2 == 0 ? 3 : 2), 0);
        lv_obj_set_style_line_color(ui.speed_ticks[i], kGraphite, 0);
    }
    ui.speed_value = make_label(page, &lv_font_montserrat_48, kWhite, "72");
    lv_obj_align(ui.speed_value, LV_ALIGN_CENTER, 0, px(-10));
    lv_obj_t *unit = make_label(page, &lv_font_montserrat_20, kQuiet, "km/h");
    lv_obj_set_style_text_letter_space(unit, px(2), 0);
    lv_obj_align(unit, LV_ALIGN_CENTER, 0, px(45));
    lv_obj_t *caption = make_label(page, &lv_font_montserrat_16, kQuiet, "LIVE SPEED");
    lv_obj_set_style_text_letter_space(caption, px(2), 0);
    lv_obj_align(caption, LV_ALIGN_BOTTOM_MID, 0, px(-49));
}

void create_compass_page() {
    lv_obj_t *page = ui.pages[MOTO_UI_PAGE_COMPASS];
    for(int i = 0; i < kCompassTickCount; ++i) {
        ui.compass_ticks[i] = lv_line_create(page);
        // update_compass() shrinks and repositions each tick to its own line.
        lv_obj_set_size(ui.compass_ticks[i], 8, 8);
        lv_obj_set_style_line_width(ui.compass_ticks[i], px(i % 3 == 0 ? 3 : 2), 0);
        lv_obj_set_style_line_color(ui.compass_ticks[i], kQuiet, 0);
    }
    for(int i = 0; i < 4; ++i) {
        ui.compass_letters[i] = make_label(page, &lv_font_montserrat_16, kQuiet, "N");
        lv_obj_set_size(ui.compass_letters[i], px(28), px(22));
        lv_obj_set_style_text_align(ui.compass_letters[i], LV_TEXT_ALIGN_CENTER, 0);
    }
    lv_obj_t *index = lv_obj_create(page);
    lv_obj_remove_style_all(index);
    lv_obj_set_size(index, px(9), px(9));
    lv_obj_set_pos(index, px(176), px(18));
    lv_obj_set_style_bg_color(index, kRed, 0);
    lv_obj_set_style_bg_opa(index, LV_OPA_COVER, 0);
    lv_obj_set_style_transform_rotation(index, 450, 0);

    ui.compass_heading = make_label(page, &lv_font_montserrat_48, kAmber, "359°");
    lv_obj_align(ui.compass_heading, LV_ALIGN_CENTER, 0, px(-37));
    ui.compass_cardinal = make_label(page, &lv_font_montserrat_20, kAmber, "N");
    lv_obj_align(ui.compass_cardinal, LV_ALIGN_CENTER, 0, px(10));
    ui.compass_speed = make_label(page, &lv_font_montserrat_20, kWhite, "72 km/h");
    lv_obj_set_style_text_letter_space(ui.compass_speed, px(1), 0);
    lv_obj_align(ui.compass_speed, LV_ALIGN_CENTER, 0, px(57));
}

void create_music_page() {
    lv_obj_t *page = ui.pages[MOTO_UI_PAGE_MUSIC];
    ui.music_source = make_label(page, &lv_font_montserrat_16, kQuiet, "");
    lv_obj_set_style_text_letter_space(ui.music_source, px(2), 0);
    lv_obj_align(ui.music_source, LV_ALIGN_TOP_MID, 0, px(37));

    ui.artwork_desc.header.magic = LV_IMAGE_HEADER_MAGIC;
    ui.artwork_desc.header.cf = LV_COLOR_FORMAT_RGB565;
    ui.artwork_desc.header.w = MOTO_ARTWORK_SIDE;
    ui.artwork_desc.header.h = MOTO_ARTWORK_SIDE;
    ui.artwork_desc.header.stride = MOTO_ARTWORK_SIDE * 2;
    ui.artwork_desc.data = ui.artwork_pixels;
    ui.artwork_desc.data_size = sizeof(ui.artwork_pixels);
    ui.music_artwork = lv_image_create(page);
    lv_image_set_src(ui.music_artwork, &ui.artwork_desc);
    lv_image_set_scale(ui.music_artwork, px(104) * 256 / MOTO_ARTWORK_SIDE);
    lv_obj_align(ui.music_artwork, LV_ALIGN_CENTER, 0, px(-57));
    lv_obj_remove_flag(ui.music_artwork, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_flag(ui.music_artwork, LV_OBJ_FLAG_HIDDEN);

    ui.music_title = make_label(page, &lv_font_montserrat_20, kWhite, "");
    lv_obj_set_width(ui.music_title, px(260));
    lv_obj_set_style_text_align(ui.music_title, LV_TEXT_ALIGN_CENTER, 0);
    lv_label_set_long_mode(ui.music_title, LV_LABEL_LONG_DOT);
    lv_obj_align(ui.music_title, LV_ALIGN_TOP_MID, 0, px(190));
    ui.music_artist = make_label(page, &lv_font_montserrat_16, kQuiet, "");
    lv_obj_set_width(ui.music_artist, px(260));
    lv_obj_set_style_text_align(ui.music_artist, LV_TEXT_ALIGN_CENTER, 0);
    lv_label_set_long_mode(ui.music_artist, LV_LABEL_LONG_DOT);
    lv_obj_align(ui.music_artist, LV_ALIGN_TOP_MID, 0, px(216));

    static const char *labels[4] = {"<<", ">", ">>", "LIKE"};
    static const int positions[4][3] = {
        {72, 254, 54}, {153, 247, 62}, {234, 254, 54}, {147, 312, 66},
    };
    for(int i = 0; i < 4; ++i) {
        ui.music_buttons[i] = lv_button_create(page);
        lv_obj_set_size(ui.music_buttons[i], px(positions[i][2]),
                        px(i == 3 ? 28 : positions[i][2]));
        lv_obj_set_pos(ui.music_buttons[i], px(positions[i][0]),
                       px(positions[i][1]));
        lv_obj_set_style_radius(ui.music_buttons[i], LV_RADIUS_CIRCLE, 0);
        lv_obj_set_style_bg_color(ui.music_buttons[i], i == 1 ? kWhite : kGraphite, 0);
        lv_obj_set_style_bg_opa(ui.music_buttons[i], LV_OPA_COVER, 0);
        lv_obj_set_style_shadow_width(ui.music_buttons[i], 0, 0);
        lv_obj_set_style_border_width(ui.music_buttons[i], 0, 0);
        // Pin the pressed appearance to the idle appearance. The LVGL default
        // theme darkens and grows pressed buttons (recolor 35% + 3 px grow);
        // on the ESP32 PPA render path that pre-composited recolor painted as
        // a hard-edged yellow-green block over the round button. Identical
        // pressed styles remove the visual state difference by construction.
        lv_obj_set_style_bg_color(ui.music_buttons[i], i == 1 ? kWhite : kGraphite,
                                  LV_STATE_PRESSED);
        lv_obj_set_style_bg_opa(ui.music_buttons[i], LV_OPA_COVER,
                                LV_STATE_PRESSED);
        lv_obj_set_style_radius(ui.music_buttons[i], LV_RADIUS_CIRCLE,
                                LV_STATE_PRESSED);
        lv_obj_set_style_shadow_width(ui.music_buttons[i], 0, LV_STATE_PRESSED);
        lv_obj_set_style_border_width(ui.music_buttons[i], 0, LV_STATE_PRESSED);
        lv_obj_set_style_recolor_opa(ui.music_buttons[i], LV_OPA_TRANSP,
                                     LV_STATE_PRESSED);
        lv_obj_set_style_transform_width(ui.music_buttons[i], 0,
                                         LV_STATE_PRESSED);
        lv_obj_set_style_transform_height(ui.music_buttons[i], 0,
                                          LV_STATE_PRESSED);
        lv_obj_add_flag(ui.music_buttons[i], LV_OBJ_FLAG_GESTURE_BUBBLE);
        lv_obj_add_event_cb(
            ui.music_buttons[i], music_button_event, LV_EVENT_CLICKED,
            reinterpret_cast<void *>(static_cast<std::intptr_t>(i)));
        ui.music_button_labels[i] = make_label(
            ui.music_buttons[i], i == 3 ? &lv_font_montserrat_16 : &lv_font_montserrat_20,
            i == 1 ? kBlack : kWhite, labels[i]);
        lv_obj_center(ui.music_button_labels[i]);
    }
}

void create_camera_page() {
    auto *page = ui.pages[MOTO_UI_PAGE_CAMERA];
    ui.camera.battery_percent = -1;
    ui.camera.elapsed_seconds = UINT32_MAX;
    ui.camera_name = make_label(page, &lv_font_montserrat_20, kWhite, "CAMERA");
    lv_obj_set_width(ui.camera_name, px(260));
    lv_obj_set_style_text_align(ui.camera_name, LV_TEXT_ALIGN_CENTER, 0);
    lv_label_set_long_mode(ui.camera_name, LV_LABEL_LONG_DOT);
    lv_obj_align(ui.camera_name, LV_ALIGN_TOP_MID, 0, px(47));
    ui.camera_status = make_label(page, &lv_font_montserrat_20, kSoft, "DISCONNECTED");
    lv_obj_align(ui.camera_status, LV_ALIGN_TOP_MID, 0, px(93));
    ui.camera_time = make_label(page, &lv_font_montserrat_48, kWhite, "--:--");
    lv_obj_align(ui.camera_time, LV_ALIGN_TOP_MID, 0, px(129));
    ui.camera_battery = make_label(page, &lv_font_montserrat_16, kSoft, "CAMERA  --%");
    lv_obj_align(ui.camera_battery, LV_ALIGN_TOP_MID, 0, px(201));

    for(int i = 0; i < 2; ++i) {
        auto *button = lv_button_create(page);
        ui.camera_buttons[i] = button;
        lv_obj_remove_style_all(button);
        lv_obj_set_height(button, px(58));
        lv_obj_remove_flag(button, LV_OBJ_FLAG_SCROLL_ON_FOCUS);
        lv_obj_remove_flag(button, LV_OBJ_FLAG_SCROLLABLE);
        lv_obj_add_flag(button, LV_OBJ_FLAG_PRESS_LOCK);
        lv_obj_set_style_radius(button, px(24), 0);
        lv_obj_set_style_bg_opa(button, LV_OPA_COVER, 0);
        lv_obj_set_style_bg_color(button, i == 0 ? kWhite : kRed, 0);
        lv_obj_set_style_bg_opa(button, LV_OPA_70, LV_STATE_PRESSED);
        lv_obj_add_flag(button, LV_OBJ_FLAG_HIDDEN);
        lv_obj_add_event_cb(button, camera_button_event, LV_EVENT_SHORT_CLICKED, nullptr);
        auto *label = make_label(button, &lv_font_montserrat_20, kBlack,
                                 i == 0 ? "RECORD" : "STOP");
        lv_obj_center(label);
    }
    ui.camera_timer = lv_timer_create(expire_camera_status, kCameraStatusLifetimeMs, nullptr);
    lv_timer_pause(ui.camera_timer);
}

void set_boot_content_opacity(void *object, int32_t opacity) {
    lv_obj_set_style_opa(static_cast<lv_obj_t *>(object), opacity, 0);
}

}  // namespace

extern "C" const lv_image_dsc_t moto_apple_logo_white;
extern "C" const lv_image_dsc_t moto_apple_logo_dark;

extern "C" void moto_nav_ui_set_boot_logo(int logo_style) {
    boot_logo_style = logo_style >= MOTO_BOOT_LOGO_BRAND &&
                              logo_style <= MOTO_BOOT_LOGO_CUSTOM
                          ? logo_style
                          : MOTO_BOOT_LOGO_BRAND;
}

extern "C" void moto_nav_ui_set_boot_image(const void *rgb565, int width, int height) {
    boot_image_descriptor_ready = false;
    if(rgb565 == nullptr || width <= 0 || height <= 0) return;
    boot_image_descriptor = {};
    boot_image_descriptor.header.magic = LV_IMAGE_HEADER_MAGIC;
    boot_image_descriptor.header.cf = LV_COLOR_FORMAT_RGB565;
    boot_image_descriptor.header.w = static_cast<std::uint32_t>(width);
    boot_image_descriptor.header.h = static_cast<std::uint32_t>(height);
    boot_image_descriptor.header.stride = static_cast<std::uint32_t>(width * 2);
    boot_image_descriptor.data_size =
        static_cast<std::uint32_t>(width * height * 2);
    boot_image_descriptor.data = static_cast<const uint8_t *>(rgb565);
    boot_image_descriptor_ready = true;
}

extern "C" void moto_nav_ui_show_boot_screen(void) {
    /* This entry point is also used while the full UI is live. Delete every
       timer that retains widget pointers before reset_ui_state() and
       lv_obj_clean() invalidate the tree. */
    if(ui.page_dots_timer != nullptr) {
        lv_timer_delete(ui.page_dots_timer);
        ui.page_dots_timer = nullptr;
    }
    if(ui.camera_timer != nullptr) {
        lv_timer_delete(ui.camera_timer);
        ui.camera_timer = nullptr;
    }
    if(ui.nav_route_motion_timer != nullptr) {
        lv_timer_delete(ui.nav_route_motion_timer);
        ui.nav_route_motion_timer = nullptr;
    }
    if(ui.nav_lifecycle_timer != nullptr) {
        lv_timer_delete(ui.nav_lifecycle_timer);
        ui.nav_lifecycle_timer = nullptr;
    }
    if(ui.nav_success_timer != nullptr) {
        lv_timer_delete(ui.nav_success_timer);
        ui.nav_success_timer = nullptr;
    }
    reset_ui_state();
    ui.screen = lv_screen_active();
    lv_obj_clean(ui.screen);
    lv_obj_remove_flag(ui.screen, LV_OBJ_FLAG_SCROLLABLE);
    const lv_color_t boot_black = LV_COLOR_MAKE(0x00, 0x00, 0x00);
    const lv_color_t boot_white = LV_COLOR_MAKE(0xFF, 0xFF, 0xFF);
    const bool white_background = boot_logo_style == MOTO_BOOT_LOGO_APPLE_WHITE;
    lv_obj_set_style_bg_color(ui.screen, white_background ? boot_white : boot_black, 0);
    lv_obj_set_style_bg_opa(ui.screen, LV_OPA_COVER, 0);

    // Keep the AMOLED background truly black and animate only the mark.
    // A single opacity animation with a delayed reverse is cheaper than
    // per-letter animation and fits inside the existing 1.25 s boot cadence.
    lv_obj_t *content = make_layer(ui.screen);
    lv_obj_set_style_opa(content, LV_OPA_TRANSP, 0);

    if(boot_logo_style == MOTO_BOOT_LOGO_APPLE_BLACK ||
       boot_logo_style == MOTO_BOOT_LOGO_APPLE_WHITE) {
        lv_obj_t *apple = lv_image_create(content);
        lv_image_set_src(apple, boot_logo_style == MOTO_BOOT_LOGO_APPLE_BLACK
                                    ? &moto_apple_logo_white
                                    : &moto_apple_logo_dark);
        /* Half size keeps the mark proportionate to the 466 px panel. */
        lv_image_set_scale(apple, LV_SCALE_NONE / 2);
        lv_obj_center(apple);
    } else if(boot_logo_style == MOTO_BOOT_LOGO_CUSTOM &&
              boot_image_descriptor_ready) {
        lv_obj_t *image = lv_image_create(content);
        lv_image_set_src(image, &boot_image_descriptor);
        lv_image_set_scale(image, 220);  /* 86 % so the mark never crops */
        lv_obj_center(image);
    } else {
        lv_obj_t *brand = make_label(content, &lv_font_montserrat_48, boot_white, "roundDisplay");
        lv_obj_center(brand);
    }

    lv_anim_t fade;
    lv_anim_init(&fade);
    lv_anim_set_var(&fade, content);
    lv_anim_set_exec_cb(&fade, set_boot_content_opacity);
    lv_anim_set_values(&fade, LV_OPA_TRANSP, LV_OPA_COVER);
    lv_anim_set_delay(&fade, 30);
    lv_anim_set_duration(&fade, 230);
    lv_anim_set_reverse_delay(&fade, 650);
    lv_anim_set_reverse_duration(&fade, 260);
    lv_anim_set_path_cb(&fade, lv_anim_path_ease_in_out);
    lv_anim_start(&fade);
}

extern "C" void moto_nav_ui_show_power_off_screen(void) {
    if(ui.screen == nullptr) return;
    if(ui.page_dots_timer != nullptr) {
        lv_timer_delete(ui.page_dots_timer);
        ui.page_dots_timer = nullptr;
    }
    if(ui.nav_route_motion_timer != nullptr) {
        lv_timer_delete(ui.nav_route_motion_timer);
        ui.nav_route_motion_timer = nullptr;
    }
    if(ui.nav_lifecycle_timer != nullptr) {
        lv_timer_delete(ui.nav_lifecycle_timer);
        ui.nav_lifecycle_timer = nullptr;
    }
    if(ui.nav_success_timer != nullptr) {
        lv_timer_delete(ui.nav_success_timer);
        ui.nav_success_timer = nullptr;
    }

    // The renderer and BLE callbacks can still update their retained widgets
    // until the rails fall or the MCU restarts. Keep that tree alive.
    lv_obj_t *overlay = make_layer(ui.screen);
    lv_obj_set_style_bg_color(overlay, LV_COLOR_MAKE(0x00, 0x00, 0x00), 0);
    lv_obj_set_style_bg_opa(overlay, LV_OPA_COVER, 0);

    lv_obj_t *brand = make_label(overlay, &lv_font_montserrat_48,
                                 LV_COLOR_MAKE(0xFF, 0xFF, 0xFF), "roundDisplay");
    lv_obj_align(brand, LV_ALIGN_CENTER, 0, px(-18));

    lv_obj_t *status = make_label(overlay, &lv_font_montserrat_16,
                                  LV_COLOR_MAKE(0xFF, 0xFF, 0xFF),
                                  "POWER OFF");
    lv_obj_set_style_text_letter_space(status, px(4), 0);
    lv_obj_align(status, LV_ALIGN_CENTER, 0, px(35));
}

namespace {
const char *battery_symbol(int percent) {
    if(percent < 10) return LV_SYMBOL_BATTERY_EMPTY;
    if(percent < 35) return LV_SYMBOL_BATTERY_1;
    if(percent < 65) return LV_SYMBOL_BATTERY_2;
    if(percent < 90) return LV_SYMBOL_BATTERY_3;
    return LV_SYMBOL_BATTERY_FULL;
}
}

extern "C" void moto_nav_ui_set_battery(int percent, bool charging) {
    if(!ui.battery) return;
    char text[32];
    if(percent >= 0) std::snprintf(text, sizeof(text), "%s %d%%",
                                  charging ? LV_SYMBOL_CHARGE : battery_symbol(percent), percent);
    else std::snprintf(text, sizeof(text), "%s --", LV_SYMBOL_BATTERY_EMPTY);
    if(std::strcmp(lv_label_get_text(ui.battery), text))
        lv_label_set_text(ui.battery, text);
    lv_obj_set_style_text_color(ui.battery, charging ? kGreen :
                                percent >= 0 && percent <= 15 ? kAmber : kWhite, 0);
    // The product face has no bottom tab/battery pill. Keep the retained label
    // hidden; the charging screen draws its own battery readout.
    lv_obj_add_flag(ui.battery, LV_OBJ_FLAG_HIDDEN);
}

extern "C" void moto_nav_ui_show_charge_screen(void) {
    auto *screen = lv_screen_active();
    lv_obj_clean(screen);
    lv_obj_set_style_bg_color(screen, lv_color_black(), 0);
    lv_obj_set_style_bg_opa(screen, LV_OPA_COVER, 0);
    ui.charge_icon = make_label(screen, &lv_font_montserrat_48, kGreen,
                                LV_SYMBOL_BATTERY_EMPTY);
    lv_obj_align(ui.charge_icon, LV_ALIGN_CENTER, 0, px(-54));
    ui.charge_value = make_label(screen, &lv_font_montserrat_48, kWhite, "--");
    lv_obj_center(ui.charge_value);
    ui.charge_status = make_label(screen, &lv_font_montserrat_16, kSoft, "");
    lv_obj_align(ui.charge_status, LV_ALIGN_CENTER, 0, px(46));
}

extern "C" void moto_nav_ui_update_charge_screen(int percent, bool charging, bool usb_present) {
    if(!ui.charge_value) return;
    char value[12] = "--";
    if(percent >= 0) std::snprintf(value, sizeof(value), "%d%%", percent);
    const char *status = !usb_present ? "" : charging ? "CHARGING" :
                         percent == 100 ? "FULL" : "USB POWER";
    const char *icon = battery_symbol(percent);
    if(std::strcmp(value, lv_label_get_text(ui.charge_value))) lv_label_set_text(ui.charge_value, value);
    if(std::strcmp(status, lv_label_get_text(ui.charge_status))) lv_label_set_text(ui.charge_status, status);
    if(std::strcmp(icon, lv_label_get_text(ui.charge_icon))) lv_label_set_text(ui.charge_icon, icon);
}

extern "C" void moto_nav_ui_create(void) {
    ui_created_us = esp_timer_get_time();
    if(ui.camera_timer != nullptr) lv_timer_delete(ui.camera_timer);
    reset_ui_state();
    ensure_nav_time_font();
    ui.screen = lv_screen_active();
    lv_obj_clean(ui.screen);
    lv_obj_remove_flag(ui.screen, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_style_bg_color(ui.screen, kBlack, 0);
    lv_obj_set_style_bg_opa(ui.screen, LV_OPA_COVER, 0);
    for(int i = 0; i < MOTO_UI_PAGE_COUNT; ++i) {
        ui.pages[i] = make_layer(ui.screen);
        lv_obj_add_flag(ui.pages[i], LV_OBJ_FLAG_GESTURE_BUBBLE);
    }
    create_navigation_page();
    create_speed_page();
    create_compass_page();
    create_music_page();
    create_camera_page();
    // A child of navigation, above its lifecycle overlay, so REC survives
    // waiting, planning and guidance without appearing on unrelated pages.
    ui.recording_dot = lv_obj_create(ui.pages[MOTO_UI_PAGE_NAVIGATION]);
    lv_obj_remove_style_all(ui.recording_dot);
    lv_obj_set_size(ui.recording_dot, px(10), px(10));
    lv_obj_set_pos(ui.recording_dot, px(115), px(41));
    lv_obj_set_style_radius(ui.recording_dot, LV_RADIUS_CIRCLE, 0);
    lv_obj_set_style_bg_color(ui.recording_dot, kRed, 0);
    lv_obj_set_style_bg_opa(ui.recording_dot, LV_OPA_COVER, 0);
    lv_obj_remove_flag(ui.recording_dot, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_remove_flag(ui.recording_dot, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_flag(ui.recording_dot, LV_OBJ_FLAG_HIDDEN);
    create_page_dots();
    ui.battery = make_label(ui.screen, &lv_font_montserrat_16, kWhite, "");
    // The product has no battery gauge on the home face; keep the object for
    // state compatibility but never show it.
    lv_obj_add_flag(ui.battery, LV_OBJ_FLAG_HIDDEN);
    lv_obj_set_style_bg_color(ui.battery, kBlack, 0);
    lv_obj_set_style_bg_opa(ui.battery, LV_OPA_90, 0);
    lv_obj_set_style_radius(ui.battery, px(8), 0);
    lv_obj_set_style_pad_hor(ui.battery, px(4), 0);
    lv_obj_align(ui.battery, LV_ALIGN_BOTTOM_MID, 0, px(-28));
    lv_obj_add_flag(ui.battery, LV_OBJ_FLAG_HIDDEN);
    // Press events are delivered to the topmost object under the finger, not
    // necessarily to its page. Register once across the finished tree so any
    // touch reliably wakes the dots, including the map and music controls.
    install_page_touch(ui.screen);

    moto_music_state_t initial_music{};
    moto_nav_ui_set_music_state(&initial_music);

    moto_ui_state_t initial{};
    initial.mode = MOTO_UI_ACQUIRING_FIX;
    initial.page = MOTO_UI_PAGE_NAVIGATION;
    initial.maneuver = MOTO_MANEUVER_STRAIGHT;
    initial.traffic = MOTO_TRAFFIC_UNKNOWN;
    moto_nav_ui_set_state(&initial);
    show_page(MOTO_UI_PAGE_NAVIGATION, true);
}

extern "C" void moto_nav_ui_set_state(const moto_ui_state_t *state) {
    if(state == nullptr || ui.screen == nullptr) return;
#if defined(ESP_PLATFORM) && defined(MOTO_UI_PROFILE)
    PROF_T0();
#endif
    show_page(state->page);
    // Hidden pages do not need to be invalidated. Page changes immediately
    // apply a fresh snapshot through PhoneNavBridge, so this keeps every page
    // correct while avoiding three full page redraws per navigation update.
    switch(ui.page) {
        case MOTO_UI_PAGE_NAVIGATION: update_navigation(state); break;
        case MOTO_UI_PAGE_SPEED: update_speedometer(state); break;
        case MOTO_UI_PAGE_COMPASS: update_compass(state); break;
        case MOTO_UI_PAGE_MUSIC:
        case MOTO_UI_PAGE_CAMERA:
        case MOTO_UI_PAGE_COUNT: break;
    }
#if defined(ESP_PLATFORM) && defined(MOTO_UI_PROFILE)
    PROF_ADD(6);
#endif
}

extern "C" void moto_nav_ui_set_motion_state(const moto_ui_state_t *state) {
    if(state == nullptr || ui.screen == nullptr) return;
    const auto page = page_visible(state->page) ? state->page : MOTO_UI_PAGE_NAVIGATION;
    if(page != ui.page) return;
    // QMI8658 samples arrive at high frequency. Only the route polyline or
    // compass rose actually changes with yaw; labels, arcs and hidden pages
    // remain untouched so LVGL submits a small, bounded dirty region.
    if(ui.page == MOTO_UI_PAGE_NAVIGATION) {
        update_building_geometry(state);
        update_road_geometry(state);
        update_route_geometry(state);
        update_nav_compass(state->heading_deg);
    } else if(ui.page == MOTO_UI_PAGE_COMPASS) {
        update_compass(state);
    }
}

extern "C" void moto_nav_ui_set_phone_connection(
    moto_ui_phone_connection_t connection) {
    if(ui.screen == nullptr || connection < MOTO_UI_PHONE_OFFLINE ||
       connection > MOTO_UI_PHONE_ONLINE) {
        return;
    }
    if(ui.phone_connection == connection) return;
    const bool became_online =
        connection == MOTO_UI_PHONE_ONLINE &&
        ui.phone_connection != MOTO_UI_PHONE_ONLINE;
    ui.phone_connection = connection;
    if(connection == MOTO_UI_PHONE_OFFLINE) ui.phone_browsing = false;
    if(became_online) {
        const bool right_after_boot =
            ui_created_us >= 0 &&
            esp_timer_get_time() - ui_created_us < kBootSuccessSuppressUs;
        ui.lifecycle_success_active = !right_after_boot;
        if(!right_after_boot && ui.nav_success_timer != nullptr) {
            lv_timer_set_period(ui.nav_success_timer,
                                kConnectionSuccessHoldMs);
            lv_timer_reset(ui.nav_success_timer);
            lv_timer_resume(ui.nav_success_timer);
        }
    } else if(connection != MOTO_UI_PHONE_ONLINE) {
        ui.lifecycle_success_active = false;
        if(ui.nav_success_timer != nullptr) {
            lv_timer_pause(ui.nav_success_timer);
        }
    }
    refresh_lifecycle();
}

extern "C" void moto_nav_ui_set_reduce_motion(uint8_t reduce_motion) {
    ui.reduce_motion = reduce_motion != 0;
    if(ui.nav_lifecycle_timer != nullptr) {
        if(ui.reduce_motion) {
            lv_timer_pause(ui.nav_lifecycle_timer);
        } else {
            lv_timer_resume(ui.nav_lifecycle_timer);
        }
    }
    refresh_lifecycle();
}

extern "C" void moto_nav_ui_set_page(moto_ui_page_t page) {
    if(ui.screen != nullptr) show_page(page, true);
}

extern "C" moto_ui_page_t moto_nav_ui_get_page(void) {
    return ui.page;
}

extern "C" void moto_nav_ui_set_page_change_callback(
    moto_page_change_callback_t callback, void *context) {
    ui.page_callback = callback;
    ui.page_callback_context = context;
}

extern "C" void moto_nav_ui_set_music_state(const moto_music_state_t *state) {
    if(state == nullptr || ui.screen == nullptr) return;
    // Direct callers can replace metadata independently of the BLE renderer.
    if(!state->connected || std::strcmp(ui.music_title_text, state->track_title ? state->track_title : "") ||
       std::strcmp(ui.music_artist_text, state->artist_name ? state->artist_name : "")) {
        moto_nav_ui_set_artwork(nullptr);
    }
    ui.music = *state;
    copy_text(ui.music_source_text, sizeof(ui.music_source_text),
              state->source_name, "MUSIC");
    copy_text(ui.music_title_text, sizeof(ui.music_title_text),
              state->track_title, "");
    copy_text(ui.music_artist_text, sizeof(ui.music_artist_text),
              state->artist_name, "");
    ui.music.source_name = ui.music_source_text;
    ui.music.track_title = ui.music_title_text;
    ui.music.artist_name = ui.music_artist_text;
    update_music_view();
}

extern "C" void moto_nav_ui_set_camera_state(const moto_camera_state_t *state) {
    if(!ui.camera_name) return;
    if(!state) {
        if(!ui.camera_page_enabled) return;
        ui.camera_page_enabled = false;
        ui.camera = {};
        lv_timer_pause(ui.camera_timer);
        ui.camera_name_text[0] = 0;
        ui.camera.battery_percent = -1;
        ui.camera.elapsed_seconds = UINT32_MAX;
        update_camera_view(true);
        if(!ui.explicit_page_order && ui.page == MOTO_UI_PAGE_CAMERA) {
            show_page(MOTO_UI_PAGE_NAVIGATION, true);
            if(ui.page_callback) ui.page_callback(MOTO_UI_PAGE_NAVIGATION, ui.page_callback_context);
        }
        update_page_dots();
        return;
    }
    const bool was_enabled = ui.camera_page_enabled;
    ui.camera_page_enabled = true;
    if(state->token != ui.camera.token || lv_tick_elaps(ui.camera_received_ms) >= kCameraStatusLifetimeMs) {
        lv_obj_add_flag(ui.recording_dot, LV_OBJ_FLAG_HIDDEN);
    }
    ui.camera = *state;
    copy_text(ui.camera_name_text, sizeof(ui.camera_name_text), state->name, "CAMERA");
    ui.camera.name = ui.camera_name_text;
    ui.camera_received_ms = lv_tick_get();
    lv_timer_reset(ui.camera_timer);
    lv_timer_resume(ui.camera_timer);
    update_camera_view();
    if(!was_enabled) reveal_page_dots();
}

extern "C" void moto_nav_ui_set_camera_command_callback(moto_camera_command_callback_t callback,
                                                          void *context) {
    ui.camera_callback = callback;
    ui.camera_callback_context = context;
}

extern "C" void moto_nav_ui_set_display_order(uint16_t order) {
    if(!ui.screen || (ui.explicit_page_order && ui.page_order == order)) return;
    ui.explicit_page_order = true;
    ui.page_order = order;
    if(!page_visible(ui.page)) show_page(MOTO_UI_PAGE_NAVIGATION, true);
    reveal_page_dots();
}

extern "C" void moto_nav_ui_set_artwork(const uint8_t *rgb565_le) {
    if(!ui.music_artwork) return;
    if(rgb565_le) {
        lv_image_cache_drop(&ui.artwork_desc);
        std::memcpy(ui.artwork_pixels, rgb565_le, sizeof(ui.artwork_pixels));
        lv_image_set_src(ui.music_artwork, &ui.artwork_desc);
        lv_obj_invalidate(ui.music_artwork);
    }
    lv_obj_set_flag(ui.music_artwork, LV_OBJ_FLAG_HIDDEN, !rgb565_le);
    lv_obj_align(ui.music_title, LV_ALIGN_TOP_MID, 0, px(rgb565_le ? 190 : 131));
    lv_obj_align(ui.music_artist, LV_ALIGN_TOP_MID, 0, px(rgb565_le ? 216 : 160));
}

extern "C" void moto_nav_ui_set_page_order(uint8_t packed_order) {
    if(ui.screen == nullptr || (!ui.explicit_page_order && ui.page_order == packed_order)) return;
    ui.explicit_page_order = false;
    ui.page_order = packed_order;
    if(!page_visible(ui.page)) show_page(MOTO_UI_PAGE_NAVIGATION, true);
    reveal_page_dots();
}

extern "C" void moto_nav_ui_set_music_page_enabled(uint8_t enabled) {
    if(ui.screen == nullptr) return;
    ui.music_page_enabled = enabled != 0;
    if(!ui.explicit_page_order && !ui.music_page_enabled && ui.page == MOTO_UI_PAGE_MUSIC) {
        show_page(MOTO_UI_PAGE_NAVIGATION, true);
    }
    update_page_dots();
}

extern "C" void moto_nav_ui_set_music_command_callback(
    moto_music_command_callback_t callback, void *context) {
    ui.music_callback = callback;
    ui.music_callback_context = context;
}

extern "C" void moto_nav_ui_set_demo_active(uint8_t enabled) {
    ui.demo_active = enabled != 0;
    refresh_lifecycle();
}

extern "C" void moto_nav_ui_set_map_focus_callback(moto_map_focus_callback_t callback, void *context) {
    ui.focus_callback = callback;
    ui.focus_context = context;
}

extern "C" void moto_nav_ui_set_demo_change_callback(
    moto_demo_change_callback_t callback, void *context) {
    ui.demo_callback = callback;
    ui.demo_callback_context = context;
}
