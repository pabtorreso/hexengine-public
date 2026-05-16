const zgui = @import("zgui");

pub fn hex(comptime h: u32) [4]f32 {
    return .{
        @as(f32, @floatFromInt((h >> 24) & 0xFF)) / 255.0,
        @as(f32, @floatFromInt((h >> 16) & 0xFF)) / 255.0,
        @as(f32, @floatFromInt((h >> 8) & 0xFF)) / 255.0,
        @as(f32, @floatFromInt(h & 0xFF)) / 255.0,
    };
}

pub const bg_page = hex(0x1A1A1AFF);
pub const bg_card = hex(0x212121FF);
pub const bg_elevated = hex(0x2D2D2DFF);
pub const bg_placeholder = hex(0x3D3D3DFF);
pub const border_subtle = hex(0x333333FF);
pub const text_primary = hex(0xFFFFFFFF);
pub const text_secondary = hex(0x777777FF);
pub const text_on_accent = hex(0x0D0D0DFF);
pub const accent_teal = hex(0x00D4AAFF);
pub const accent_orange = hex(0xFF6B35FF);
pub const gizmo_red = hex(0xFF4444FF);

pub fn applyTheme() void {
    const s = zgui.getStyle();
    s.setColor(.window_bg, bg_card);
    s.setColor(.child_bg, bg_card);
    s.setColor(.popup_bg, bg_card);
    s.setColor(.border, border_subtle);
    s.setColor(.title_bg, bg_page);
    s.setColor(.title_bg_active, bg_page);
    s.setColor(.title_bg_collapsed, bg_page);
    s.setColor(.menu_bar_bg, bg_card);
    s.setColor(.tab, bg_card);
    s.setColor(.tab_hovered, bg_elevated);
    s.setColor(.tab_selected, bg_elevated);
    s.setColor(.frame_bg, bg_page);
    s.setColor(.frame_bg_hovered, bg_elevated);
    s.setColor(.frame_bg_active, bg_elevated);
    s.setColor(.button, bg_elevated);
    s.setColor(.button_hovered, bg_placeholder);
    s.setColor(.button_active, accent_teal);
    s.setColor(.header, bg_elevated);
    s.setColor(.header_hovered, bg_placeholder);
    s.setColor(.header_active, accent_teal);
    s.setColor(.scrollbar_bg, bg_card);
    s.setColor(.scrollbar_grab, bg_placeholder);
    s.setColor(.scrollbar_grab_hovered, text_secondary);
    s.setColor(.scrollbar_grab_active, accent_teal);
    s.setColor(.separator, border_subtle);
    s.setColor(.text, text_primary);
    s.setColor(.text_disabled, text_secondary);
    s.setColor(.slider_grab, accent_teal);
    s.setColor(.slider_grab_active, accent_teal);
    s.setColor(.check_mark, accent_teal);
    s.setColor(.resize_grip, bg_placeholder);
    s.setColor(.resize_grip_hovered, accent_teal);
    s.setColor(.resize_grip_active, accent_teal);
    s.setColor(.docking_preview, accent_teal);

    s.window_rounding = 4;
    s.frame_rounding = 4;
    s.grab_rounding = 2;
    s.tab_rounding = 4;
    s.scrollbar_rounding = 2;
    s.window_border_size = 1;
    s.frame_border_size = 0;
    s.item_spacing = .{ 8, 4 };
    s.item_inner_spacing = .{ 4, 4 };
    s.window_padding = .{ 8, 8 };
}
