pub const Screen = enum { launcher, editor };

pub const FolderBrowserTarget = enum {
    export_path,
    new_project_parent,
    open_project,
};

pub const State = struct {
    // ── Top-level screen routing ───────────────────────────────
    current_screen: Screen = .launcher,

    // ── Active project (set when entering the editor) ──────────
    project_path: [512:0]u8 = [_:0]u8{0} ** 512,
    project_name: [128:0]u8 = [_:0]u8{0} ** 128,

    // ── Editor layout / UI flags ───────────────────────────────
    layout_initialized: bool = false,
    show_add_node: bool = false,
    show_settings: bool = false,
    show_save_as_modal: bool = false,
    show_open_scene_modal: bool = false,
    tool: i32 = 0,
    mode: i32 = 0,
    show_grid: bool = true,
    show_gizmos: bool = true,
    snap_grid: bool = false,
    grid_size: f32 = 1,
    cam_speed: f32 = 10,
    auto_save: bool = true,
    /// Seconds between successive auto-save writes when auto_save is true.
    auto_save_interval: f32 = 30,
    /// Time accumulator for auto-save scheduling.
    auto_save_timer: f32 = 0,
    /// True when the world has been mutated since the last save.
    scene_dirty: bool = false,
    settings_tab: i32 = 0,
    console_filter: i32 = 0,
    viewport_hovered: bool = false, // TODO: migrate to ViewportState fully

    /// Absolute path of the currently-open .scene.json (empty when never saved).
    current_scene_path: [512:0]u8 = [_:0]u8{0} ** 512,
    /// Buffer for the "Save Scene As…" name input.
    save_as_name: [128:0]u8 = [_:0]u8{0} ** 128,

    // ── Export modal ───────────────────────────────────────────
    show_export_modal: bool = false,
    export_name: [64:0]u8 = [_:0]u8{0} ** 64,
    export_mode: i32 = 0, // 0: Debug, 1: ReleaseFast, 2: ReleaseSmall
    export_os: i32 = 0, // 0: Native (Windows), 1: Linux
    export_path: [256:0]u8 = [_:0]u8{0} ** 256,

    // ── Folder browser ─────────────────────────────────────────
    show_folder_browser: bool = false,
    folder_browser_initialized: bool = false,
    folder_browser_needs_refresh: bool = true,
    folder_browser_path: [512:0]u8 = [_:0]u8{0} ** 512,
    folder_browser_target: FolderBrowserTarget = .export_path,

    // ── Launcher state ─────────────────────────────────────────
    launcher_show_new_modal: bool = false,
    launcher_new_project_name: [128:0]u8 = [_:0]u8{0} ** 128,
    launcher_new_project_parent: [512:0]u8 = [_:0]u8{0} ** 512,
    launcher_status: [256:0]u8 = [_:0]u8{0} ** 256,
};

pub var current: State = .{};
