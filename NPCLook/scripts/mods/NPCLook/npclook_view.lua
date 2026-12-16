local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local loc = util.localize

local UIRenderer = require("scripts/managers/ui/ui_renderer")
local UIWidget = require("scripts/managers/ui/ui_widget")
local UIWorkspaceSettings = require("scripts/settings/ui/ui_workspace_settings")
local TextInputPassTemplates = require("scripts/ui/pass_templates/text_input_pass_templates")

local VIEW_NAME = "npclook_studio_view"
local PREVIEW_VIEW_NAME = "npclook_studio_preview_view"
local NONE = loc("generic_none")
local W, H = 1920, 1080
local PAD = 22
local LEFT_X, LEFT_W = PAD, 410
local RIGHT_X, RIGHT_W = W - PAD - 410, 410
local CENTER_X = LEFT_X + LEFT_W + 18
local CENTER_W = RIGHT_X - 18 - CENTER_X
local HEADER_Y = 8
local HEADER_HEIGHT = 56
local HEADER_CONTENT_Y = HEADER_Y + 8
local TOP_Y = 76
local FOOTER_Y = 940
local EXTRA_ACTION_X = CENTER_X + CENTER_W - 420
local VISUAL_PANEL_W = 236
local VISUAL_PANEL_X = EXTRA_ACTION_X - VISUAL_PANEL_W - 8
-- Above the bottom row of slot controls; above the transform rows while those show
local VISUAL_PANEL_BOTTOM = 891
local VISUAL_PANEL_BOTTOM_TRANSFORM = 790
local VISUAL_ROW_H = 30
local VISUAL_ROW_GAP = 4
local VISUAL_PANEL_MIN_H = VISUAL_ROW_H

local C = {
    transparent = { 0, 0, 0, 0 },
    screen_tint = { 110, 3, 5, 7 },
    panel = { 248, 10, 13, 17 },
    panel_alt = { 238, 17, 21, 27 },
    panel_soft = { 225, 22, 27, 34 },
    line = { 255, 157, 124, 58 },
    line_dim = { 170, 96, 82, 52 },
    text = { 255, 221, 224, 216 },
    dim = { 255, 134, 140, 139 },
    gold = { 255, 255, 207, 112 },
    green = { 255, 132, 222, 151 },
    blue = { 255, 119, 181, 232 },
    red = { 255, 242, 97, 83 },
    button = { 224, 36, 42, 50 },
    button_hover = { 238, 65, 75, 88 },
    selected = { 235, 78, 65, 34 },
    selected_hover = { 245, 104, 84, 42 },
    changed = { 232, 44, 73, 51 },
    hidden = { 232, 78, 31, 31 },
    disabled = { 210, 23, 26, 30 },
}

local STUDIO_FONTS = {
    machine_medium = true,
    proxima_nova_bold = true,
    proxima_nova_medium = true,
    itc_novarese_medium = true,
    itc_novarese_bold = true,
    mono_tide_medium = true,
    friz_quadrata = true,
    arial = true,
}
local DEFAULT_FONT = "machine_medium"
local INPUT_WIDGET_NAMES = { "search_input", "preset_name_input", "look_code_input", "opacity_input", "isolate_opacity_input" }

-- Opacity fields: the snapshot value they show, the action that sets it, what they belong to and their only tab
local OPACITY_INPUTS = {
    { name = "opacity_input", field = "selected_opacity", action = "set_opacity", subject = "selected_slot" },
    { name = "isolate_opacity_input", field = "isolate_opacity", action = "isolate_opacity", tab = "meshes" },
}

local function close_view(view_name)
    local ui_manager = Managers.ui

    if ui_manager and ui_manager:view_active(view_name) then
        ui_manager:close_view(view_name)
    end
end

-- Widget definitions

local function rule_definition()
    return UIWidget.create_definition({
        {
            pass_type = "rect",
            style_id = "bg",
            style = {
                color = C.line,
                size = { 10, 1 },
                offset = { 0, 0, 3 },
            },
        },
    }, "panel")
end

local function label_definition()
    return UIWidget.create_definition({
        {
            pass_type = "text",
            style_id = "text",
            value_id = "label",
            value = "",
            style = {
                font_size = 16,
                font_type = "machine_medium",
                text_horizontal_alignment = "left",
                text_vertical_alignment = "center",
                text_color = C.text,
                drop_shadow = true,
                offset = { 0, 0, 5 },
                size = { 10, 10 },
            },
            change_function = function(content, style)
                style.text_color = content._color or C.text
            end,
        },
    }, "panel")
end

local GIZMO_MODES = {
    { mode = "move", label = "ui_gizmo_move" },
    { mode = "rotate", label = "ui_gizmo_rotate" },
    { mode = "scale", label = "ui_gizmo_scale" },
}

local TRANSFORM_FIELDS = {
    {
        field = "px", label = "X", x = CENTER_X + 178, y = 827,
        width = 142, input_x = CENTER_X + 225, input_width = 66,
        delta = 0.01, decimals = 4,
    },
    {
        field = "py", label = "Y", x = CENTER_X + 326, y = 827,
        width = 142, input_x = CENTER_X + 373, input_width = 66,
        delta = 0.01, decimals = 4,
    },
    {
        field = "pz", label = "Z", x = CENTER_X + 474, y = 827,
        width = 142, input_x = CENTER_X + 521, input_width = 66,
        delta = 0.01, decimals = 4,
    },
    {
        field = "rx", label = "RX", x = CENTER_X + 178, y = 858,
        width = 132, input_x = CENTER_X + 228, input_width = 54,
        delta = 5, decimals = 3,
    },
    {
        field = "ry", label = "RY", x = CENTER_X + 316, y = 858,
        width = 132, input_x = CENTER_X + 366, input_width = 54,
        delta = 5, decimals = 3,
    },
    {
        field = "rz", label = "RZ", x = CENTER_X + 454, y = 858,
        width = 132, input_x = CENTER_X + 504, input_width = 54,
        delta = 5, decimals = 3,
    },
    {
        field = "scale", label = "S", x = CENTER_X + 592, y = 858,
        width = 138, input_x = CENTER_X + 639, input_width = 62,
        delta = 0.05, decimals = 4, scale_mode = "uniform",
    },
    {
        field = "scale_x", label = "X", x = CENTER_X + 592, y = 796,
        width = 138, input_x = CENTER_X + 639, input_width = 62,
        decimals = 4, scale_mode = "xyz",
    },
    {
        field = "scale_y", label = "Y", x = CENTER_X + 592, y = 827,
        width = 138, input_x = CENTER_X + 639, input_width = 62,
        decimals = 4, scale_mode = "xyz",
    },
    {
        field = "scale_z", label = "Z", x = CENTER_X + 592, y = 858,
        width = 138, input_x = CENTER_X + 639, input_width = 62,
        decimals = 4, scale_mode = "xyz",
    },
}

local TRANSFORM_INPUT_PASSES = table.clone(TextInputPassTemplates.simple_input_field)

table.append(TRANSFORM_INPUT_PASSES, {
    {
        pass_type = "logic",
        value = function(pass, ui_renderer, ui_style, content, position, size)
            local styles = ui_style.parent
            local display_style = styles and styles.display_text
            local caret_style = styles and styles.input_caret

            if not display_style or not caret_style then
                return
            end

            local text = tostring(content.display_text or "")
            local _, _, _, text_caret = UIRenderer.text_size(
                ui_renderer,
                text,
                display_style.font_type,
                display_style.font_size
            )
            local text_width = text_caret and text_caret[1] or 0
            local target_offset = math.max(3, math.floor((size[1] - text_width) * 0.5))
            local previous_offset = display_style.offset and display_style.offset[1] or 0
            local delta = target_offset - previous_offset

            display_style.offset[1] = target_offset
            caret_style.offset[1] = (caret_style.offset[1] or 0) + delta

            local selection_style = styles.selection

            if selection_style and selection_style.offset and content.selected_text then
                selection_style.offset[1] = (selection_style.offset[1] or 0) + delta
            end
        end,
    },
})

local function transform_input_definition(x, y, width)
    return UIWidget.create_definition(
        TRANSFORM_INPUT_PASSES,
        "panel",
        {
            input_text = "",
            display_text = "",
            placeholder_text = "0",
            max_length = 16,
            hotspot = {
                use_is_focused = true,
            },
        },
        { width, 26 },
        {
            focused = { color = C.gold },
            background = { color = C.panel_alt },
            baseline = { color = C.line_dim },
            display_text = {
                font_type = "machine_medium",
                font_size = 11,
                text_color = C.text,
                text_horizontal_alignment = "left",
                offset = { 3, 0, 2 },
                size_addition = { -6, 0 },
            },
            active_placeholder = {
                font_type = "machine_medium",
                font_size = 11,
                text_color = C.dim,
                text_horizontal_alignment = "center",
                offset = { 3, 0, 2 },
                size_addition = { -6, 0 },
            },
            input_caret = { color = C.gold },
            selection = { color = { 120, 157, 124, 58 } },
            limit_text = { visible = false },
        },
        { offset = { x, y, 24 } }
    )
end

local function button_definition()
    return UIWidget.create_definition({
        {
            pass_type = "hotspot",
            content_id = "hotspot",
            style_id = "hotspot",
            style = {
                size = { 10, 10 },
                offset = { 0, 0, 6 },
            },
        },
        {
            pass_type = "rect",
            style_id = "line",
            style = {
                color = C.line_dim,
                size = { 10, 10 },
                offset = { 0, 0, 2 },
            },
        },
        {
            pass_type = "rect",
            style_id = "fill",
            style = {
                color = C.button,
                size = { 8, 8 },
                offset = { 1, 1, 3 },
            },
            change_function = function(content, style)
                if content.disabled then
                    style.color = C.disabled
                elseif content._hidden then
                    style.color = content.hotspot.is_hover and C.red or C.hidden
                elseif content._selected then
                    style.color = content.hotspot.is_hover and C.selected_hover or C.selected
                elseif content._changed then
                    style.color = content.hotspot.is_hover and C.button_hover or C.changed
                elseif content.hotspot.is_hover then
                    style.color = C.button_hover
                else
                    style.color = content._fill or C.button
                end
            end,
        },
        {
            pass_type = "text",
            style_id = "title",
            value_id = "label",
            value = "",
            style = {
                font_size = 15,
                font_type = "machine_medium",
                text_horizontal_alignment = "left",
                text_vertical_alignment = "center",
                text_color = C.text,
                drop_shadow = true,
                offset = { 8, 2, 5 },
                size = { 10, 24 },
            },
            change_function = function(content, style)
                style.text_color = content.disabled and C.dim or (content._title_color or C.text)
            end,
        },
        {
            pass_type = "text",
            style_id = "sub",
            value_id = "sub",
            value = "",
            style = {
                font_size = 12,
                font_type = "machine_medium",
                text_horizontal_alignment = "left",
                text_vertical_alignment = "center",
                text_color = C.dim,
                drop_shadow = true,
                offset = { 8, 24, 5 },
                size = { 10, 22 },
            },
            change_function = function(content, style)
                style.text_color = content.disabled and C.dim or (content._sub_color or C.dim)
            end,
        },
    }, "panel")
end

local Definitions = {
    scenegraph_definition = {
        screen = UIWorkspaceSettings.screen,
        panel = {
            parent = "screen",
            vertical_alignment = "center",
            horizontal_alignment = "center",
            size = { W, H },
            position = { 0, 0, 100 },
        },
    },
    widget_definitions = {
        frame = UIWidget.create_definition({
            -- {
            --     pass_type = "rect",
            --     style_id = "screen_tint",
            --     style = {
            --         color = C.screen_tint,
            --         size = { W, H },
            --         offset = { 0, 0, 0 },
            --     },
            -- },
            {
                pass_type = "rect",
                style_id = "header",
                style = {
                    color = C.panel,
                    size = { W - PAD * 2, HEADER_HEIGHT },
                    offset = { PAD, HEADER_Y, 1 },
                },
            },
            {
                pass_type = "rect",
                style_id = "left",
                style = {
                    color = C.panel,
                    size = { LEFT_W, 844 },
                    offset = { LEFT_X, TOP_Y, 1 },
                },
            },
            {
                pass_type = "rect",
                style_id = "right",
                style = {
                    color = C.panel,
                    size = { RIGHT_W, 844 },
                    offset = { RIGHT_X, TOP_Y, 1 },
                },
            },
            {
                pass_type = "rect",
                style_id = "center_top",
                style = {
                    color = C.panel_soft,
                    size = { CENTER_W, HEADER_HEIGHT },
                    offset = { CENTER_X, HEADER_Y, 2 },
                },
            },
            {
                pass_type = "rect",
                style_id = "visual_panel",
                style = {
                    color = C.panel,
                    size = { VISUAL_PANEL_W, VISUAL_PANEL_MIN_H },
                    offset = { VISUAL_PANEL_X, VISUAL_PANEL_BOTTOM - VISUAL_PANEL_MIN_H, 1 },
                    visible = false,
                },
            },
            {
                pass_type = "rect",
                style_id = "footer",
                style = {
                    color = C.panel,
                    size = { W - PAD * 2, 116 },
                    offset = { PAD, FOOTER_Y, 1 },
                },
            },
            {
                pass_type = "rect",
                style_id = "left_line",
                style = {
                    color = C.line,
                    size = { LEFT_W, 2 },
                    offset = { LEFT_X, TOP_Y, 2 },
                },
            },
            {
                pass_type = "rect",
                style_id = "right_line",
                style = {
                    color = C.line,
                    size = { RIGHT_W, 2 },
                    offset = { RIGHT_X, TOP_Y, 2 },
                },
            },
            {
                pass_type = "rect",
                style_id = "footer_line",
                style = {
                    color = C.line,
                    size = { W - PAD * 2, 2 },
                    offset = { PAD, FOOTER_Y, 2 },
                },
            },
        }, "panel"),
        search_input = UIWidget.create_definition(
            TextInputPassTemplates.simple_input_field,
            "panel",
            {
                input_text = "",
                display_text = "",
                placeholder_text = loc("ui_search_placeholder"),
                max_length = 80,
                hotspot = {
                    use_is_focused = true,
                },
            },
            { 324, 36 },
            {
                focused = {
                    color = C.gold,
                },
                background = {
                    color = C.panel_alt,
                },
                baseline = {
                    color = C.line,
                },
                display_text = {
                    font_type = "machine_medium",
                    font_size = 14,
                    text_color = C.text,
                    offset = { 8, 0, 2 },
                    size_addition = { -16, 0 },
                },
                active_placeholder = {
                    font_type = "machine_medium",
                    font_size = 13,
                    text_color = C.dim,
                    offset = { 8, 0, 2 },
                    size_addition = { -16, 0 },
                },
                input_caret = {
                    color = C.gold,
                },
                selection = {
                    color = { 120, 157, 124, 58 },
                },
                limit_text = {
                    visible = false,
                },
            },
            {
                offset = { RIGHT_X + 14, TOP_Y + 92, 20 },
            }
        ),
        preset_name_input = UIWidget.create_definition(
            TextInputPassTemplates.simple_input_field,
            "panel",
            {
                input_text = "",
                display_text = "",
                placeholder_text = loc("ui_preset_name_placeholder"),
                max_length = 48,
                hotspot = {
                    use_is_focused = true,
                },
            },
            { 240, 36 },
            {
                focused = {
                    color = C.gold,
                },
                background = {
                    color = C.panel_alt,
                },
                baseline = {
                    color = C.line,
                },
                display_text = {
                    font_type = "machine_medium",
                    font_size = 13,
                    text_color = C.text,
                    offset = { 8, 0, 2 },
                    size_addition = { -16, 0 },
                },
                active_placeholder = {
                    font_type = "machine_medium",
                    font_size = 12,
                    text_color = C.dim,
                    offset = { 8, 0, 2 },
                    size_addition = { -16, 0 },
                },
                input_caret = {
                    color = C.gold,
                },
                selection = {
                    color = { 120, 157, 124, 58 },
                },
                limit_text = {
                    visible = false,
                },
            },
            {
                offset = { LEFT_X + 16, TOP_Y + 744, 20 },
            }
        ),
        look_code_input = UIWidget.create_definition(
            TextInputPassTemplates.simple_input_field,
            "panel",
            {
                input_text = "",
                display_text = "",
                placeholder_text = loc("ui_look_code_placeholder"),
                max_length = 24000,
                hotspot = {
                    use_is_focused = true,
                },
            },
            { 1170, 32 },
            {
                focused = {
                    color = C.gold,
                },
                background = {
                    color = C.panel_alt,
                },
                baseline = {
                    color = C.line,
                },
                display_text = {
                    font_type = "machine_medium",
                    font_size = 12,
                    text_color = C.text,
                    offset = { 8, 0, 2 },
                    size_addition = { -16, 0 },
                },
                active_placeholder = {
                    font_type = "machine_medium",
                    font_size = 12,
                    text_color = C.dim,
                    offset = { 8, 0, 2 },
                    size_addition = { -16, 0 },
                },
                input_caret = {
                    color = C.gold,
                },
                selection = {
                    color = { 120, 157, 124, 58 },
                },
                limit_text = {
                    visible = false,
                },
            },
            {
                offset = { PAD + 132, FOOTER_Y + 65, 20 },
            }
        ),
        opacity_input = transform_input_definition(
            VISUAL_PANEL_X - 86,
            895,
            70
        ),
        isolate_opacity_input = transform_input_definition(
            LEFT_X + 324,
            TOP_Y + 799,
            70
        ),
        rebuild_error = UIWidget.create_definition({
            {
                pass_type = "rect",
                style_id = "backdrop",
                style = {
                    color = { 252, 8, 2, 2 },
                    size = { W - PAD * 2, H - 120 },
                    offset = { PAD, 72, 900 },
                },
                visibility_function = function(content)
                    return type(content) == "table" and content.show == true
                end,
            },
            {
                pass_type = "rect",
                style_id = "border",
                style = {
                    color = C.red,
                    size = { W - PAD * 2 - 32, H - 152 },
                    offset = { PAD + 16, 88, 901 },
                },
                visibility_function = function(content)
                    return type(content) == "table" and content.show == true
                end,
            },
            {
                pass_type = "rect",
                style_id = "inner",
                style = {
                    color = { 255, 18, 10, 10 },
                    size = { W - PAD * 2 - 36, H - 156 },
                    offset = { PAD + 18, 90, 902 },
                },
                visibility_function = function(content)
                    return type(content) == "table" and content.show == true
                end,
            },
            {
                pass_type = "text",
                style_id = "title",
                value_id = "title",
                value = loc("ui_studio_error"),
                style = {
                    font_size = 30,
                    font_type = "machine_medium",
                    text_horizontal_alignment = "center",
                    text_vertical_alignment = "center",
                    text_color = C.red,
                    drop_shadow = true,
                    size = { W - PAD * 2 - 80, 60 },
                    offset = { PAD + 40, 118, 905 },
                },
                visibility_function = function(content)
                    return type(content) == "table" and content.show == true
                end,
            },
            {
                pass_type = "text",
                style_id = "body",
                value_id = "body",
                value = "",
                style = {
                    font_size = 17,
                    font_type = "machine_medium",
                    text_horizontal_alignment = "left",
                    text_vertical_alignment = "top",
                    text_color = C.text,
                    drop_shadow = true,
                    size = { W - PAD * 2 - 120, H - 330 },
                    offset = { PAD + 60, 200, 905 },
                },
                visibility_function = function(content)
                    return type(content) == "table" and content.show == true
                end,
            },
        }, "panel", {
            show = false,
            title = loc("ui_studio_error"),
            body = "",
        }),
    },
}

for i = 1, #TRANSFORM_FIELDS do
    local spec = TRANSFORM_FIELDS[i]
    Definitions.widget_definitions["transform_" .. spec.field .. "_input"] = transform_input_definition(
        spec.input_x, spec.y, spec.input_width
    )
end

local POOL_DEFINITIONS = {
    rule = rule_definition,
    label = label_definition,
    button = button_definition,
}

local NPCLookStudioView = class("NPCLookStudioView", "BaseView")

NPCLookStudioView.init = function(self, settings, context)
    NPCLookStudioView.super.init(self, Definitions, settings, context)

    self._pass_draw = true
    self._pass_input = false
    self._context = context or {}
    self._preview_player = self._context.player
    self._actions = {}
    self._used = {}
    self._pool_widgets = { rule = {}, label = {}, button = {} }
    self._snapshot = nil
    self._session_attached = false
    self._last_rebuild_error = nil
    self._ui_failed = false
    self._rebuild_retry = util.new_retry()
    self._last_search_text = ""
    self._last_transform_text = {}
    self._transform_input_slot = nil
    self._focused_transform_field = nil
    self._opacity_input_subjects = {}
    self:_read_text_settings()

    for i = 1, #TRANSFORM_FIELDS do
        local widget = self._widgets_by_name and self._widgets_by_name["transform_" .. TRANSFORM_FIELDS[i].field .. "_input"]

        if widget then
            widget.visible = false
        end
    end

    for _, spec in ipairs(OPACITY_INPUTS) do
        local widget = self:_widget(spec.name)

        if widget then
            widget.visible = false
        end
    end

    local preset_name_input = self._widgets_by_name and self._widgets_by_name.preset_name_input

    if preset_name_input then
        preset_name_input.visible = false
    end
end

NPCLookStudioView._read_text_settings = function(self)
    local font = mod:get("studio_font")
    local scale = tonumber(mod:get("studio_text_scale")) or 100

    self._font_type = STUDIO_FONTS[font] and font or DEFAULT_FONT
    self._text_scale = math.clamp(scale, 70, 150) / 100

    local input_names = table.clone(INPUT_WIDGET_NAMES)

    for i = 1, #TRANSFORM_FIELDS do
        input_names[#input_names + 1] = "transform_" .. TRANSFORM_FIELDS[i].field .. "_input"
    end

    for i = 1, #input_names do
        local widget = self._widgets_by_name and self._widgets_by_name[input_names[i]]
        local style = widget and widget.style

        for _, style_id in ipairs({ "display_text", "active_placeholder" }) do
            local text_style = type(style) == "table" and style[style_id]

            if type(text_style) == "table" then
                text_style.npclook_base_font_size = text_style.npclook_base_font_size or text_style.font_size or 12
                text_style.font_size = self:_font_size(text_style.npclook_base_font_size)
                text_style.font_type = self._font_type
            end
        end
    end
end

NPCLookStudioView._font_size = function(self, size)
    return math.max(6, math.floor((size or 16) * (self._text_scale or 1) + 0.5))
end

NPCLookStudioView._api = function(self)
    return mod.npclook_view_api
end

NPCLookStudioView._widget = function(self, name)
    return self._widgets_by_name and self._widgets_by_name[name]
end

NPCLookStudioView._input_content = function(self, widget_name)
    local widget = self:_widget(widget_name)
    local content = widget and widget.content

    return type(content) == "table" and content or nil
end

NPCLookStudioView._deactivate_input = function(self, content)
    if type(content) ~= "table" then
        return
    end

    content.is_writing = false
    content.console_is_writing = nil
    content.selected_text = nil
    content._selection_start = nil
    content._selection_end = nil
    content._is_selecting = nil

    local hotspot = content.hotspot

    if type(hotspot) == "table" then
        hotspot.is_selected = false
        hotspot.is_focused = false
        hotspot.on_pressed = false
    end
end

NPCLookStudioView._stop_all_inputs = function(self)
    for _, name in ipairs(INPUT_WIDGET_NAMES) do
        self:_deactivate_input(self:_input_content(name))
    end

    self:_stop_transform_inputs()
end

NPCLookStudioView._input_was_pressed = function(self, content)
    local hotspot = type(content) == "table" and content.hotspot or nil

    return content and content.is_writing and type(hotspot) == "table" and hotspot.on_pressed == true
end

NPCLookStudioView._input_hotspot_hovered = function(self)
    for _, name in ipairs(INPUT_WIDGET_NAMES) do
        local hotspot = self:_widget(name).content.hotspot

        if hotspot.is_hover or hotspot.on_pressed then
            return true
        end
    end

    for i = 1, #TRANSFORM_FIELDS do
        local hotspot = self:_transform_input_content(TRANSFORM_FIELDS[i].field).hotspot

        if hotspot.is_hover or hotspot.on_pressed then
            return true
        end
    end

    return false
end

-- Keeps the preview gizmo from grabbing through buttons, inputs and the confirmation box
NPCLookStudioView._pointer_over_ui = function(self)
    if self._preset_confirmation or self:_input_hotspot_hovered() then
        return true
    end

    for _, widget in ipairs(self._actions) do
        if widget.content.hotspot.is_hover then
            return true
        end
    end

    return false
end

NPCLookStudioView._set_input_text = function(self, widget_name, value, stop_writing)
    local content = self:_input_content(widget_name)

    if not content then
        return false
    end

    value = tostring(value or "")
    content.input_text = value
    content.display_text = value
    content.selected_text = nil
    content._selection_start = nil
    content._selection_end = nil
    content.caret_position = Utf8 and Utf8.string_length and Utf8.string_length(value) + 1 or #value + 1
    content.force_caret_update = true

    if stop_writing then
        self:_deactivate_input(content)
    end

    return true
end

NPCLookStudioView._set_search_text = function(self, value, stop_writing)
    local changed = self:_set_input_text("search_input", value, stop_writing)

    if changed then
        self._last_search_text = tostring(value or "")
    end

    return changed
end

NPCLookStudioView._sync_opacity_input = function(self, snapshot, visible)
    for _, spec in ipairs(OPACITY_INPUTS) do
        local widget = self:_widget(spec.name)
        local content = widget.content
        local shown = visible == true and snapshot ~= nil and (spec.tab == nil or spec.tab == snapshot.studio_tab)

        widget.visible = shown

        if shown then
            local subject = spec.subject and snapshot[spec.subject] or spec.name
            local changed = subject ~= self._opacity_input_subjects[spec.name]

            self._opacity_input_subjects[spec.name] = subject

            if changed or not content.is_writing then
                self:_set_input_text(spec.name, tostring(snapshot[spec.field]), changed)
            end
        else
            self:_deactivate_input(content)
            self._opacity_input_subjects[spec.name] = nil
        end
    end
end

-- The opacity field just pressed, else the one being typed in; a pressed one takes over from the other
NPCLookStudioView._focused_opacity_input = function(self)
    local writing

    for _, spec in ipairs(OPACITY_INPUTS) do
        local content = self:_input_content(spec.name)

        if self:_input_was_pressed(content) then
            for _, other in ipairs(OPACITY_INPUTS) do
                if other ~= spec then
                    self:_deactivate_input(self:_input_content(other.name))
                end
            end

            return content
        elseif content.is_writing then
            writing = content
        end
    end

    return writing
end

NPCLookStudioView._commit_opacity_input = function(self, api)
    local changed = false

    for _, spec in ipairs(OPACITY_INPUTS) do
        local content = self:_input_content(spec.name)

        if content.is_writing then
            local current = self._snapshot[spec.field]
            local value = util.normalize_opacity(tonumber(content.input_text) or current)

            self:_deactivate_input(content)
            self:_set_input_text(spec.name, tostring(value), true)

            if value ~= current then
                self:_dispatch_action(api, { kind = spec.action, value = value })
                changed = true
            end
        end
    end

    return changed
end

NPCLookStudioView._cancel_opacity_input = function(self)
    for _, spec in ipairs(OPACITY_INPUTS) do
        if self:_input_content(spec.name).is_writing then
            self:_set_input_text(spec.name, tostring(self._snapshot[spec.field]), true)
        end
    end
end

NPCLookStudioView._transform_input_content = function(self, field)
    return self:_input_content("transform_" .. tostring(field) .. "_input")
end

NPCLookStudioView._format_transform_input = function(self, value, decimals)
    local formatted = string.format("%." .. tostring(decimals or 4) .. "f", tonumber(value) or 0)
    formatted = string.gsub(formatted, "0+$", "")
    formatted = string.gsub(formatted, "%.$", "")

    return formatted == "-0" and "0" or formatted
end

NPCLookStudioView._set_transform_input = function(self, spec, value, stop_writing)
    local text = self:_format_transform_input(value, spec.decimals)
    local changed = self:_set_input_text("transform_" .. spec.field .. "_input", text, stop_writing)

    if changed then
        self._last_transform_text[spec.field] = text
    end

    return changed
end

NPCLookStudioView._sync_transform_inputs = function(self, snapshot, visible)
    visible = visible == true and snapshot and snapshot.can_edit_extra_transform == true
    local slot = visible and snapshot.selected_slot or nil
    local slot_changed = slot ~= self._transform_input_slot

    self._transform_input_slot = slot

    local xyz_scale = visible and snapshot.selected_extra_transform.xyz_scale == true

    for i = 1, #TRANSFORM_FIELDS do
        local spec = TRANSFORM_FIELDS[i]
        local widget = self:_widget("transform_" .. spec.field .. "_input")
        local content = widget and widget.content
        local field_visible = visible
            and (spec.scale_mode == nil
                or spec.scale_mode == "xyz" and xyz_scale
                or spec.scale_mode == "uniform" and not xyz_scale)

        if widget then
            widget.visible = field_visible
        end

        if type(content) == "table" then
            if not field_visible then
                self:_deactivate_input(content)
            elseif slot_changed or not content.is_writing then
                self:_set_transform_input(spec, snapshot.selected_extra_transform[spec.field], slot_changed)
            end
        end
    end
end

NPCLookStudioView._active_transform_input = function(self)
    local active = {}
    local pressed
    local remembered

    for i = 1, #TRANSFORM_FIELDS do
        local spec = TRANSFORM_FIELDS[i]
        local content = self:_transform_input_content(spec.field)

        if content and content.is_writing then
            local entry = { spec = spec, content = content }
            active[#active + 1] = entry

            local hotspot = content.hotspot

            if type(hotspot) == "table" and hotspot.on_pressed then
                pressed = entry
            elseif spec.field == self._focused_transform_field then
                remembered = entry
            end
        end
    end

    local chosen = pressed or remembered or active[1]

    if not chosen then
        self._focused_transform_field = nil
        return nil, nil
    end

    for i = 1, #active do
        local entry = active[i]

        if entry ~= chosen then
            self:_deactivate_input(entry.content)
        end
    end

    self._focused_transform_field = chosen.spec.field

    return chosen.spec, chosen.content
end

NPCLookStudioView._stop_transform_inputs = function(self)
    for i = 1, #TRANSFORM_FIELDS do
        self:_deactivate_input(self:_transform_input_content(TRANSFORM_FIELDS[i].field))
    end

    self._focused_transform_field = nil
end

-- One guard per action, so a faulty action reports instead of closing the view
NPCLookStudioView._dispatch_action = function(self, api, action)
    local ok, handled = pcall(api.action, action)

    if not ok then
        mod:error("Studio action failed: %s", tostring(handled))
        return false
    end

    return handled ~= false
end

NPCLookStudioView._submit_look_code = function(self, api)
    local content = self:_input_content("look_code_input")
    local code = content and tostring(content.input_text or "") or ""

    if code == "" then
        return false
    end

    self:_dispatch_action(api, { kind = "import_code", code = code })

    if content then
        self:_deactivate_input(content)
    end

    return true
end

NPCLookStudioView._set_rebuild_error = function(self, message)
    local widget = self:_widget("rebuild_error")

    if not widget then
        return false
    end

    local content = widget.content

    if type(content) ~= "table" then
        return false
    end

    widget.visible = true
    content.show = true
    content.title = loc("ui_studio_error")
    content.body = tostring(message or loc("generic_unknown_error"))

    return true
end

NPCLookStudioView._clear_rebuild_error = function(self)
    local widget = self:_widget("rebuild_error")
    local content = widget and widget.content

    if type(content) == "table" then
        content.show = false
    end
end

NPCLookStudioView._reset_pools = function(self)
    self._used = { rule = 0, label = 0, button = 0 }
    self._actions = {}

    for _, pool in pairs(self._pool_widgets) do
        for i = 1, #pool do
            local widget = pool[i]
            widget.visible = false

            if widget.content.hotspot then
                widget.content.hotspot.on_pressed = false
                widget.content.hotspot.on_released = false
            end
        end
    end
end

NPCLookStudioView._take = function(self, pool_name)
    local index = self._used[pool_name] + 1
    local pool = self._pool_widgets[pool_name]
    local widget = pool[index]

    if not widget then
        local name = pool_name .. "_" .. index
        widget = self:_create_widget(name, POOL_DEFINITIONS[pool_name]())
        pool[index] = widget
        self._widgets[#self._widgets + 1] = widget
    end

    widget.visible = true
    self._used[pool_name] = index

    return widget
end

NPCLookStudioView._rule = function(self, x, y, width, color)
    local widget = self:_take("rule")
    local style = widget.style.bg

    style.offset[1], style.offset[2] = x, y
    style.size[1], style.size[2] = width, 1
    style.color = color or C.line_dim

    return true
end

NPCLookStudioView._text = function(self, text, x, y, width, height, size, color, alignment)
    local widget = self:_take("label")
    local content = widget.content
    local style = widget.style.text

    content.label = tostring(text or "")
    content._color = color or C.text
    style.offset[1], style.offset[2] = x, y
    style.size[1], style.size[2] = width, height
    style.font_size = self:_font_size(size or 16)
    style.font_type = self._font_type or DEFAULT_FONT
    style.text_horizontal_alignment = alignment or "left"

    return true
end

NPCLookStudioView._button = function(self, label, sub, x, y, width, height, action, state)
    local widget = self:_take("button")
    local content = widget.content

    state = type(state) == "table" and state or {}

    content.label = tostring(label or "")
    content.sub = tostring(sub or "")
    content._action = action
    content._selected = state.selected == true
    content._changed = state.changed == true
    content._hidden = state.hidden == true
    content._fill = state.fill
    content._title_color = state.title_color
    content._sub_color = state.sub_color
    content.disabled = state.disabled == true

    local hotspot = widget.style.hotspot
    local line = widget.style.line
    local fill = widget.style.fill
    local title = widget.style.title
    local sub_style = widget.style.sub
    local text_inset = state.compact and 2 or 8

    hotspot.offset[1], hotspot.offset[2] = x, y
    hotspot.size[1], hotspot.size[2] = width, height
    line.offset[1], line.offset[2] = x, y
    line.size[1], line.size[2] = width, height
    fill.offset[1], fill.offset[2] = x + 1, y + 1
    fill.size[1], fill.size[2] = math.max(width - 2, 0), math.max(height - 2, 0)
    title.offset[1], title.offset[2] = x + text_inset, y + (height <= 34 and 0 or 2)
    title.size[1], title.size[2] = math.max(width - text_inset * 2, 0), height <= 34 and height or math.min(26, height * 0.48)
    title.text_horizontal_alignment = state.align or "left"
    title.font_size = self:_font_size(state.font_size or 15)
    title.font_type = self._font_type or DEFAULT_FONT
    sub_style.offset[1], sub_style.offset[2] = x + text_inset, y + math.max(18, height * 0.45)
    sub_style.size[1], sub_style.size[2] = math.max(width - text_inset * 2, 0), math.max(0, height * 0.48)
    sub_style.text_horizontal_alignment = state.align or "left"
    sub_style.font_size = self:_font_size(state.sub_size or 12)
    sub_style.font_type = self._font_type or DEFAULT_FONT

    if height <= 34 then
        content.sub = ""
    end

    if action and not content.disabled then
        self._actions = type(self._actions) == "table" and self._actions or {}
        self._actions[#self._actions + 1] = widget
    end

    return true
end

NPCLookStudioView._selector_row = function(self, label, y, left_action, right_action, state)
    state = type(state) == "table" and state or {}

    local x = VISUAL_PANEL_X
    local arrow_w = 30
    local gap = 4
    local toggle_w = state.toggle_action and 30 or 0
    local toggle_gap = toggle_w > 0 and gap or 0
    local center_x = x + arrow_w + gap
    local center_w = VISUAL_PANEL_W - arrow_w * 2 - gap * 2 - toggle_gap - toggle_w
    local toggle_x = center_x + center_w + gap
    local right_x = toggle_w > 0 and toggle_x + toggle_w + gap or toggle_x

    self:_button("<", "", x, y, arrow_w, VISUAL_ROW_H, left_action, {
        align = "center",
        compact = true,
        disabled = state.left_disabled == true,
        font_size = 13,
    })
    self:_text(
        label,
        center_x,
        y,
        center_w,
        VISUAL_ROW_H,
        state.font_size or 9,
        state.title_color or C.text,
        "center"
    )

    if state.toggle_action then
        self:_button(
            state.toggle_label or "X",
            "",
            toggle_x,
            y,
            toggle_w,
            VISUAL_ROW_H,
            state.toggle_action,
            {
                align = "center",
                compact = true,
                font_size = 12,
                disabled = state.toggle_disabled == true,
                title_color = state.toggle_enabled and C.green or C.dim,
            }
        )
    end

    self:_button(">", "", right_x, y, arrow_w, VISUAL_ROW_H, right_action, {
        align = "center",
        compact = true,
        disabled = state.right_disabled == true,
        font_size = 13,
    })

    if state.mode_action then
        self:_button(
            state.mode_label or "M",
            "",
            x - 34,
            y,
            30,
            VISUAL_ROW_H,
            state.mode_action,
            {
                align = "center",
                compact = true,
                font_size = 8,
                title_color = C.gold,
            }
        )
    end
end

local function details_text(details, show_authored_slots)
    if not details then
        return loc("ui_details_select_piece")
    end

    local rows = {
        tostring(details.name or ""),
        loc("ui_details_base_unit", tostring(details.base_unit or string.lower(NONE))),
    }

    if show_authored_slots then
        local slots = {}

        for i = 1, #(details.slots or {}) do
            slots[#slots + 1] = tostring(details.slots[i])
        end

        rows[#rows + 1] = loc("ui_details_authored_slots", #slots > 0 and table.concat(slots, ", ") or string.lower(NONE))
    end

    if #(details.hide_slots or {}) > 0 then
        rows[#rows + 1] = loc("ui_details_hide_slots", table.concat(details.hide_slots, ", "))
    end

    if type(details.unit_category) == "string" and details.unit_category ~= "" then
        rows[#rows + 1] = loc("ui_details_unit_type", details.unit_category)
    end

    if type(details.package_source) == "string" and details.package_source ~= "" then
        rows[#rows + 1] = loc("ui_details_package_source", details.package_source)
    end

    if type(details.package_name) == "string" and details.package_name ~= "" then
        rows[#rows + 1] = loc("ui_details_package", details.package_name)
    end

    if tonumber(details.package_count) and details.package_count > 0 then
        rows[#rows + 1] = loc("ui_details_package_count", tonumber(details.package_count))
    end

    if tonumber(details.membership_count) and details.membership_count > 0 then
        rows[#rows + 1] = loc("ui_details_membership_count", tonumber(details.membership_count))
    end

    if tonumber(details.package_members) and details.package_members > 0 then
        rows[#rows + 1] = loc("ui_details_package_members", tonumber(details.package_members))
    end

    if type(details.variant_parse_failure) == "string" and details.variant_parse_failure ~= "" then
        rows[#rows + 1] = loc("ui_details_variant_parse_failure", details.variant_parse_failure)
    end

    if tonumber(details.mesh_count) then
        rows[#rows + 1] = loc("ui_details_mesh_count", tonumber(details.mesh_count))
    end

    if #(details.variant_families or {}) > 0 then
        local names = {}
        for _, family in ipairs(details.variant_families) do
            names[#names + 1] = tostring(type(family) == "table" and family.name or family)
        end
        rows[#rows + 1] = loc("ui_details_variant_families", table.concat(names, ", "))
    end

    if tonumber(details.estimated_variant_combinations)
        and details.estimated_variant_combinations > 0 then
        rows[#rows + 1] = loc(
            "ui_details_variant_combinations",
            tonumber(details.estimated_variant_combinations)
        )
    end

    if #(details.visibility_groups or {}) > 0 then
        rows[#rows + 1] = loc(
            "ui_details_visibility_groups",
            table.concat(details.visibility_groups, ", ")
        )
    end

    return table.concat(rows, "\n")
end

-- Layout

local LOOK_ONLY_PASSES = { "center_top", "visual_panel", "right", "right_line" }
local LOOK_ONLY_INPUTS = { "preset_name_input", "search_input" }

-- The character screen keeps the left panel (body type)
NPCLookStudioView._apply_frame_mode = function(self, inspect_mode, character_screen)
    local frame = self:_widget("frame")
    local style = frame and frame.style

    if type(style) ~= "table" then
        return false
    end

    for _, pass_name in ipairs({ "left", "left_line", "right", "right_line" }) do
        if type(style[pass_name]) == "table" then
            style[pass_name].visible = not inspect_mode
        end
    end

    for _, pass_name in ipairs(LOOK_ONLY_PASSES) do
        if type(style[pass_name]) == "table" then
            style[pass_name].visible = not inspect_mode and not character_screen
        end
    end

    -- if type(style.screen_tint) == "table" and type(style.screen_tint.color) == "table" then
    --     style.screen_tint.color[1] = inspect_mode and 72 or C.screen_tint[1]
    -- end

    if type(style.header) == "table" then
        style.header.visible = true
        style.header.color = inspect_mode and { 220, 10, 13, 17 } or C.panel
    end

    if type(style.footer) == "table" then
        style.footer.visible = true
        style.footer.color = inspect_mode and { 220, 10, 13, 17 } or C.panel
    end

    if type(style.footer_line) == "table" then
        style.footer_line.visible = true
    end

    for _, widget_name in ipairs({ "search_input", "preset_name_input", "look_code_input" }) do
        local input_widget = self:_widget(widget_name)

        if input_widget then
            local hidden = inspect_mode or character_screen and table.contains(LOOK_ONLY_INPUTS, widget_name)

            input_widget.visible = not hidden

            if hidden and type(input_widget.content) == "table" then
                self:_deactivate_input(input_widget.content)
            end
        end
    end

    return true
end

NPCLookStudioView._rebuild_inspect = function(self, snapshot)
    self:_text(loc("ui_inspect_title"), PAD + 18, HEADER_CONTENT_Y, 470, 36, 27, C.gold)

    local dirty_text = snapshot.dirty_count > 0 and loc("ui_staged_changes", snapshot.dirty_count) or loc("ui_stage_matches")
    local return_x = W - 238
    local dirty_width = 400
    local dirty_x = return_x - dirty_width - 24

    self:_text(dirty_text, dirty_x, HEADER_CONTENT_Y, dirty_width, 36, 20, snapshot.dirty_count > 0 and C.gold or C.green, "right")
    self:_button(
        loc("ui_return"),
        "",
        return_x,
        HEADER_Y + 7,
        126,
        34,
        { kind = "toggle_inspect" },
        { align = "center", font_size = 12 }
    )
    self:_button(loc("ui_close"), "", W - 96, HEADER_Y + 7, 52, 34, { kind = "_close" }, { align = "center", font_size = 18 })

    local camera_x = W * 0.5 - 250
    self:_button(
        loc("ui_camera_full"),
        "",
        camera_x,
        88,
        82,
        34,
        { kind = "_camera", camera = "full" },
        { align = "center", selected = snapshot.camera_focus == "full" }
    )
    self:_button(
        loc("ui_camera_head"),
        "",
        camera_x + 88,
        88,
        82,
        34,
        { kind = "_camera", camera = "head" },
        { align = "center", selected = snapshot.camera_focus == "head" }
    )
    self:_button(
        loc("ui_camera_torso"),
        "",
        camera_x + 176,
        88,
        82,
        34,
        { kind = "_camera", camera = "torso" },
        { align = "center", selected = snapshot.camera_focus == "torso" }
    )
    self:_button(
        loc("ui_camera_legs"),
        "",
        camera_x + 264,
        88,
        82,
        34,
        { kind = "_camera", camera = "legs" },
        { align = "center", selected = snapshot.camera_focus == "legs" }
    )
    self:_button(
        loc("ui_reset_camera"),
        "",
        camera_x + 352,
        88,
        148,
        34,
        { kind = "reset_camera" },
        { align = "center", font_size = 11 }
    )

    local selected_name = snapshot.selected_details and snapshot.selected_details.name
    local preview_label

    for i = 1, #(snapshot.items or {}) do
        local item = snapshot.items[i]

        if item.selected then
            preview_label = item.label
            break
        end
    end

    if not preview_label or preview_label == "" then
        preview_label = selected_name or (snapshot.selected_item and tostring(snapshot.selected_item)) or loc("ui_staged_outfit")
    end

    self:_text(loc("ui_previewing"), PAD + 24, FOOTER_Y + 13, 220, 24, 13, C.dim)
    self:_text(string.upper(tostring(preview_label)), PAD + 24, FOOTER_Y + 38, 560, 34, 18, C.gold)
    self:_text(loc("ui_destination", tostring(snapshot.selected_slot_label)), PAD + 24, FOOTER_Y + 72, 560, 24, 12, C.dim)

    self:_button(
        loc("ui_previous_piece"),
        "",
        W * 0.5 - 420,
        FOOTER_Y + 25,
        160,
        38,
        { kind = "cycle_item", delta = -1 },
        { align = "center", font_size = 11 }
    )
    self:_button(
        loc("ui_next_piece"),
        "",
        W * 0.5 - 254,
        FOOTER_Y + 25,
        160,
        38,
        { kind = "cycle_item", delta = 1 },
        { align = "center", font_size = 11 }
    )
    self:_button(
        loc("ui_wear"),
        "",
        W * 0.5 - 78,
        FOOTER_Y + 25,
        150,
        38,
        { kind = "wear_item" },
        {
            align = "center",
            font_size = 12,
            disabled = snapshot.selected_item == nil or not snapshot.selected_item_applicable,
        }
    )
    self:_button(
        loc("ui_empty_slot"),
        "",
        W * 0.5 + 78,
        FOOTER_Y + 25,
        132,
        38,
        { kind = "empty_slot" },
        { align = "center", font_size = 11 }
    )
    self:_button(
        snapshot.selected_hidden and loc("ui_show_slot") or loc("ui_hide_slot"),
        "",
        W * 0.5 + 216,
        FOOTER_Y + 25,
        116,
        38,
        { kind = "hide_slot" },
        {
            align = "center",
            font_size = 11,
            title_color = C.red,
        }
    )

    self:_button(loc("ui_apply_player"), "", W - PAD - 214, FOOTER_Y + 25, 192, 42, { kind = "commit" }, {
        align = "center",
        font_size = 14,
        title_color = snapshot.dirty_count > 0 and C.gold or C.green,
    })
    self:_text(snapshot.feedback or "", W * 0.5 - 430, FOOTER_Y + 72, 860, 24, 12, C.text, "center")

end

NPCLookStudioView._open_preset_confirmation = function(self, action, name)
    if type(action) ~= "table" then
        return false
    end

    self._preset_confirmation = {
        action = action,
        name = tostring(name or ""),
    }
    self:_stop_all_inputs()

    return true
end

NPCLookStudioView._clear_preset_confirmation = function(self)
    self._preset_confirmation = nil
end

NPCLookStudioView._rebuild_preset_confirmation = function(self)
    local confirmation = self._preset_confirmation

    if not confirmation then
        return
    end

    for i = 1, #(self._actions or {}) do
        local widget = self._actions[i]

        if widget and widget.content then
            widget.content.disabled = true
        end
    end

    for _, widget_name in ipairs({ "search_input", "preset_name_input", "look_code_input" }) do
        local input_widget = self:_widget(widget_name)

        if input_widget then
            input_widget.visible = false
        end
    end

    local action = confirmation.action
    local deleting = action.kind == "delete_player_preset"
    local panel_w = 520
    local panel_h = 190
    local panel_x = math.floor((W - panel_w) * 0.5)
    local panel_y = math.floor((H - panel_h) * 0.5)
    local message = deleting
        and loc("ui_preset_delete_confirm", confirmation.name)
        or loc("ui_preset_save_confirm", confirmation.name)

    self:_button("", "", panel_x, panel_y, panel_w, panel_h, nil, {
        disabled = true,
        fill = C.panel,
    })
    self:_text(loc("ui_preset_confirm_title"), panel_x + 24, panel_y + 20, panel_w - 48, 34, 22, C.gold, "center")
    self:_text(message, panel_x + 30, panel_y + 67, panel_w - 60, 48, 15, C.text, "center")
    self:_button(
        loc("ui_cancel"),
        "",
        panel_x + 62,
        panel_y + 132,
        170,
        36,
        { kind = "_cancel_preset_confirmation" },
        { align = "center", font_size = 13 }
    )
    self:_button(
        loc("ui_confirm"),
        "",
        panel_x + panel_w - 232,
        panel_y + 132,
        170,
        36,
        { kind = "_confirm_preset_confirmation" },
        { align = "center", font_size = 13, title_color = deleting and C.red or C.gold }
    )
end

NPCLookStudioView._rebuild_safe = function(self)
    -- _rebuild clears the dynamic widgets, not the error panel
    local ok, err = xpcall(function()
        self:_rebuild()
    end, util.traceback)

    if ok then
        self._ui_failed = false
        util.reset_retry(self._rebuild_retry)
        util.report_once(self, "_last_rebuild_error", nil)
        self:_clear_rebuild_error()
        return true
    end

    local message = tostring(err or loc("generic_unknown_error"))
    self._ui_failed = true
    util.record_attempt(self._rebuild_retry)
    self:_reset_pools()

    self:_set_rebuild_error(message)

    util.report_once(self, "_last_rebuild_error", message, function(new_message)
        mod:error("Studio rebuild failed: %s", new_message)
    end)

    return false
end

NPCLookStudioView._rebuild_mesh_column = function(self, snapshot)
    self:_text(loc("ui_results", snapshot.mesh_count), LEFT_X + 224, TOP_Y + 14, 170, 28, 11, C.dim, "right")
    self:_button(
        loc("ui_reset_meshes"),
        "",
        LEFT_X + 16,
        TOP_Y + 50,
        150,
        32,
        { kind = "reset_meshes" },
        {
            align = "center",
            font_size = 10,
            title_color = C.red,
            disabled = not snapshot.has_mesh_state,
        }
    )
    self:_button(
        snapshot.mesh_all_hidden and loc("ui_show_all") or loc("ui_hide_all"),
        "",
        LEFT_X + 172,
        TOP_Y + 50,
        140,
        32,
        { kind = "toggle_all_meshes_hidden" },
        {
            align = "center",
            font_size = 10,
            title_color = snapshot.mesh_all_hidden and C.red or C.text,
            disabled = not snapshot.can_edit_meshes or snapshot.mesh_count == 0,
        }
    )
    self:_button(
        loc("ui_previous_page"),
        "",
        LEFT_X + 318,
        TOP_Y + 50,
        24,
        32,
        { kind = "mesh_page", delta = -1 },
        { align = "center", compact = true }
    )
    self:_text(loc("ui_page", snapshot.mesh_page, snapshot.mesh_page_count), LEFT_X + 344, TOP_Y + 50, 30, 32, 11, C.dim, "center")
    self:_button(
        loc("ui_next_page"),
        "",
        LEFT_X + 378,
        TOP_Y + 50,
        20,
        32,
        { kind = "mesh_page", delta = 1 },
        { align = "center", compact = true }
    )

    local mesh_y = TOP_Y + 92

    if not snapshot.can_edit_meshes then
        self:_text(loc("ui_mesh_no_piece"), LEFT_X + 16, mesh_y + 20, LEFT_W - 32, 34, 14, C.dim, "center")
    elseif #snapshot.mesh_rows == 0 then
        self:_text(loc("ui_mesh_scanning"), LEFT_X + 16, mesh_y + 20, LEFT_W - 32, 34, 14, C.dim, "center")
    end

    for i = 1, #snapshot.mesh_rows do
        local row = snapshot.mesh_rows[i]

        self:_button(row.label, row.sub, LEFT_X + 14, mesh_y, LEFT_W - 96, 50,
            { kind = "select_mesh", mesh = row.id },
            {
                selected = row.selected,
                hidden = row.hidden,
                title_color = row.hidden and C.red or row.selected and C.gold or C.text,
            })
        self:_button(
            row.hidden and loc("ui_show") or loc("ui_hide"),
            "",
            LEFT_X + LEFT_W - 78,
            mesh_y + 8,
            64,
            34,
            { kind = "toggle_mesh_hidden", mesh = row.id },
            {
                align = "center",
                font_size = 10,
                title_color = row.hidden and C.red or C.text,
            }
        )
        mesh_y = mesh_y + 55
    end

    self:_rule(LEFT_X + 16, TOP_Y + 712, LEFT_W - 32)
    self:_text(snapshot.mesh_target_label or loc("ui_mesh_whole_piece"), LEFT_X + 16, TOP_Y + 720, LEFT_W - 32, 25, 17, C.gold)
    self:_button(
        loc("ui_isolate_piece"),
        "",
        LEFT_X + 16,
        TOP_Y + 754,
        LEFT_W - 32,
        34,
        { kind = "toggle_isolate" },
        {
            selected = snapshot.isolate_piece,
            align = "center",
            font_size = 11,
            title_color = snapshot.isolate_piece and C.green or C.text,
        }
    )
    self:_text(loc("ui_isolate_opacity"), LEFT_X + 16, TOP_Y + 796, 260, 32, 12, C.dim)
end

local BODY_TYPE_ROWS = {
    { label = "ui_body_own" },
    { body_type = "male", label = "ui_body_male" },
    { body_type = "female", label = "ui_body_female" },
    { body_type = "muscular", label = "ui_body_muscular" },
}

local LIBRARY_ROWS_Y = TOP_Y + 136

-- Title, count, pages and the clear button of the right column
NPCLookStudioView._rebuild_library_list = function(self, snapshot, title, count, page, page_count, page_action)
    self:_text(title, RIGHT_X + 16, TOP_Y + 14, RIGHT_W - 32, 28, 20, C.gold)
    self:_text(loc("ui_results", count), RIGHT_X + 200, TOP_Y + 14, 198, 28, 11, C.dim, "right")
    self:_button(
        loc("ui_previous_page"),
        "",
        RIGHT_X + 322,
        TOP_Y + 50,
        22,
        32,
        { kind = page_action, delta = -1 },
        { align = "center", compact = true }
    )
    self:_text(loc("ui_page", page, page_count), RIGHT_X + 346, TOP_Y + 50, 28, 32, 10, C.dim, "center")
    self:_button(
        loc("ui_next_page"),
        "",
        RIGHT_X + 376,
        TOP_Y + 50,
        22,
        32,
        { kind = page_action, delta = 1 },
        { align = "center", compact = true }
    )
    self:_button(loc("ui_close"), "", RIGHT_X + 344, TOP_Y + 92, 54, 36, { kind = "_clear_search" }, {
        align = "center",
        font_size = 14,
        disabled = snapshot.item_search == "",
    })
end

NPCLookStudioView._rebuild_character_screen = function(self, snapshot)
    self:_text(loc("ui_body_title"), LEFT_X + 16, TOP_Y + 14, LEFT_W - 32, 28, 20, C.gold)

    local y = TOP_Y + 56

    for i = 1, #BODY_TYPE_ROWS do
        local row = BODY_TYPE_ROWS[i]
        local selected = snapshot.body_type == row.body_type

        self:_button(loc(row.label), "", LEFT_X + 14, y, LEFT_W - 28, 44,
            { kind = "set_body_type", body_type = row.body_type },
            {
                selected = selected,
                disabled = row.body_type ~= nil and not snapshot.body_types_available,
                title_color = selected and C.gold or C.text,
            })
        y = y + 49
    end

    -- local library = snapshot.footstep_library
    --
    -- self:_rebuild_library_list(snapshot, loc("ui_footsteps_title"), library.count, library.page, library.page_count, "footstep_page")
    --
    -- local row_y = LIBRARY_ROWS_Y
    --
    -- if #library.rows == 0 then
    --     self:_text(loc("ui_no_matching_pieces"), RIGHT_X + 14, row_y + 16, RIGHT_W - 28, 36, 15, C.dim, "center")
    -- end
    --
    -- for i = 1, #library.rows do
    --     local row = library.rows[i]
    --     local selected = snapshot.footstep == row.event
    --
    --     self:_button(row.label, row.sub, RIGHT_X + 14, row_y, RIGHT_W - 28, 56,
    --         { kind = "set_footstep", footstep = row.event },
    --         { selected = selected, title_color = selected and C.gold or C.text })
    --     row_y = row_y + 61
    -- end
    --
    -- self:_button(loc("ui_footstep_own"), "", RIGHT_X + 16, TOP_Y + 652, RIGHT_W - 32, 36,
    --     { kind = "set_footstep" },
    --     { align = "center", font_size = 11, selected = snapshot.footstep == nil })
end

local LEFT_TABS = {
    { tab = "look", label = "ui_tab_presets" },
    { tab = "meshes", label = "ui_tab_meshes" },
}

NPCLookStudioView._rebuild_left_tabs = function(self, snapshot)
    for i = 1, #LEFT_TABS do
        local entry = LEFT_TABS[i]

        self:_button(loc(entry.label), "", LEFT_X + 14 + (i - 1) * 104, TOP_Y + 12, 98, 32,
            { kind = "studio_tab", tab = entry.tab },
            { selected = snapshot.studio_tab == entry.tab, align = "center", font_size = 11 })
    end
end

NPCLookStudioView._rebuild_preset_column = function(self, snapshot)
    self:_button(loc("ui_previous_page"), "", LEFT_X + 318, TOP_Y + 50, 24, 32,
        { kind = "preset_page", delta = -1 }, { align = "center", compact = true })
    self:_text(loc("ui_page", snapshot.preset_page, snapshot.preset_page_count), LEFT_X + 344, TOP_Y + 50, 30, 32, 11, C.dim, "center")
    self:_button(loc("ui_next_page"), "", LEFT_X + 378, TOP_Y + 50, 20, 32,
        { kind = "preset_page", delta = 1 }, { align = "center", compact = true })

    local y = TOP_Y + 92

    for _, preset in ipairs(snapshot.presets) do
        self:_button(preset.label, "", LEFT_X + 14, y, LEFT_W - 28, 56,
            { kind = "select_preset", preset = preset.id },
            { selected = preset.selected, title_color = preset.selected and C.gold or C.text })
        y = y + 61
    end

    if #snapshot.presets == 0 then
        self:_text(loc("ui_no_player_presets"), LEFT_X + 16, y + 20, LEFT_W - 32, 34, 14, C.dim, "center")
    end

    self:_rule(LEFT_X + 16, TOP_Y + 644, LEFT_W - 32)
    self:_text(snapshot.selected_preset and string.upper(snapshot.selected_preset) or NONE,
        LEFT_X + 16, TOP_Y + 652, LEFT_W - 32, 25, 17, C.gold)
    self:_button(loc("ui_save_player_preset"), "", LEFT_X + 262, TOP_Y + 744, 128, 36,
        { kind = "_save_player_preset" }, { align = "center", font_size = 10 })
    self:_button(loc("ui_load_player_preset"), "", LEFT_X + 16, TOP_Y + 792, 180, 36,
        { kind = "load_player_preset" },
        { align = "center", font_size = 11, disabled = snapshot.selected_preset == nil })
    self:_button(loc("ui_delete_player_preset"), "", LEFT_X + 202, TOP_Y + 792, 188, 36,
        { kind = "delete_player_preset" },
        { align = "center", font_size = 11, title_color = C.red, disabled = snapshot.selected_preset == nil })
end

NPCLookStudioView._rebuild = function(self)
    self:_reset_pools()

    local snapshot = self._snapshot

    if not snapshot then
        self:_apply_frame_mode(false)
        self:_sync_transform_inputs({}, false)
        self:_sync_opacity_input(nil, false)

        local preset_name_input = self:_widget("preset_name_input")

        if preset_name_input then
            preset_name_input.visible = false
        end

        self:_text(loc("ui_studio_title"), PAD + 18, HEADER_CONTENT_Y, 520, 34, 26, C.gold)
        self:_text(loc("error_bridge_not_ready"), PAD + 18, 92, 600, 34, 17, C.red)
        return
    end

    local character_screen = snapshot.studio_tab == "character"

    self:_apply_frame_mode(snapshot.inspect_mode, character_screen)
    self:_sync_transform_inputs(snapshot, not snapshot.inspect_mode and not character_screen)
    self:_sync_opacity_input(snapshot, not snapshot.inspect_mode and not character_screen)

    local frame = self:_widget("frame")
    local frame_style = frame and frame.style
    local show_asset_slot = not snapshot.inspect_mode and snapshot.asset_slot_label ~= nil
    local show_mask_controls = not snapshot.inspect_mode
        and not show_asset_slot
        and snapshot.visual_options_mode == "masks"
        and snapshot.can_edit_masks
    local show_variant_controls = not snapshot.inspect_mode
        and not show_asset_slot
        and not show_mask_controls
        and snapshot.can_edit_variants
    local visual_row_count = show_asset_slot and 1
        or show_mask_controls and #snapshot.mask_rows
        or show_variant_controls and (snapshot.can_switch_variant_controls and 3 or 2)
        or 0
    local visual_panel_height = visual_row_count > 0
        and visual_row_count * VISUAL_ROW_H + (visual_row_count - 1) * VISUAL_ROW_GAP
        or VISUAL_PANEL_MIN_H
    local visual_panel_y = (snapshot.can_edit_extra_transform and VISUAL_PANEL_BOTTOM_TRANSFORM or VISUAL_PANEL_BOTTOM)
        - visual_panel_height

    if type(frame_style) == "table" then
        local panel_style = frame_style.visual_panel

        if type(panel_style) == "table" then
            panel_style.visible = visual_row_count > 0 and not character_screen
            panel_style.offset[1] = VISUAL_PANEL_X
            panel_style.offset[2] = visual_panel_y
            panel_style.size[1] = VISUAL_PANEL_W
            panel_style.size[2] = visual_panel_height
        end
    end

    if snapshot.inspect_mode then
        self:_rebuild_inspect(snapshot)
        return
    end

    local preset_name_input = self:_widget("preset_name_input")

    if preset_name_input then
        preset_name_input.visible = snapshot.studio_tab == "look"
    end

    local search_input = self:_widget("search_input")

    if search_input then
        local search_content = search_input.content

        if type(search_content) == "table" then
            -- search_content.placeholder_text = character_screen and loc("ui_search_footsteps_placeholder")
            search_content.placeholder_text = snapshot.node_mode and loc("ui_search_nodes_placeholder")
                or loc("ui_search_placeholder")
        end
    end

    self:_text(loc("ui_studio_title"), PAD + 18, HEADER_CONTENT_Y, 196, 36, 27, C.gold)

    local studio_tabs = {
        { tab = "look", label = loc("ui_tab_look"), selected = not character_screen },
        { tab = "character", label = loc("ui_tab_character"), selected = character_screen },
    }

    for i = 1, #studio_tabs do
        local entry = studio_tabs[i]

        self:_button(entry.label, "", LEFT_X + 218 + (i - 1) * 118, HEADER_Y + 11, 112, 34,
            { kind = "studio_tab", tab = entry.tab },
            { selected = entry.selected, align = "center", font_size = 12 })
    end

    local dirty_text = snapshot.dirty_count > 0 and loc("ui_staged_changes", snapshot.dirty_count) or loc("ui_stage_matches")
    local dirty_color = snapshot.dirty_count > 0 and C.gold or C.green

    self:_text(dirty_text, RIGHT_X + 16, HEADER_CONTENT_Y, RIGHT_W - 112, 36, 21, dirty_color, "right")
    self:_button(loc("ui_close"), "", W - 96, HEADER_Y + 7, 52, 34, { kind = "_close" }, { align = "center", font_size = 18 })

    if character_screen then
        self:_rebuild_character_screen(snapshot)
        self:_rebuild_bottom_bar(snapshot)

        return
    end

    self:_rebuild_left_tabs(snapshot)

    if snapshot.studio_tab == "meshes" then
        self:_rebuild_mesh_column(snapshot)
    else
        self:_rebuild_preset_column(snapshot)
    end

    -- Library column
    self:_rebuild_library_list(snapshot, loc("ui_piece_library"), snapshot.item_result_count, snapshot.item_page, snapshot.item_page_count, "item_page")

    local library_modes = {
        { mode = "slot", label = loc("ui_mode_slot"), width = 46, font_size = 9 },
        { mode = "all", label = loc("ui_mode_all"), width = 38, font_size = 9 },
        { mode = "units", label = loc("ui_mode_units"), width = 50, font_size = 8, disabled = not snapshot.can_use_units },
        { mode = "assets", label = loc("ui_mode_assets"), width = 54, font_size = 8, disabled = not snapshot.can_use_assets },
        { mode = "materials", label = loc("ui_mode_materials"), width = 52, font_size = 7, disabled = not snapshot.can_pick_materials },
        { mode = "nodes", label = loc("ui_mode_nodes"), width = 46, font_size = 8, disabled = not snapshot.can_use_nodes },
    }
    local mode_x = RIGHT_X + 16

    for i = 1, #library_modes do
        local entry = library_modes[i]

        self:_button(
            entry.label,
            "",
            mode_x,
            TOP_Y + 50,
            entry.width,
            32,
            { kind = "item_mode", mode = entry.mode },
            {
                selected = snapshot.item_mode == entry.mode,
                align = "center",
                font_size = entry.font_size,
                disabled = entry.disabled == true,
            }
        )
        mode_x = mode_x + entry.width + 4
    end

    local item_y = LIBRARY_ROWS_Y

    if #(snapshot.items or {}) == 0 then
        self:_text(loc("ui_no_matching_pieces"), RIGHT_X + 14, item_y + 16, RIGHT_W - 28, 36, 15, C.dim, "center")
    end

    for i = 1, #(snapshot.items or {}) do
        local item = snapshot.items[i]
        self:_button(item.label, item.sub, RIGHT_X + 14, item_y, RIGHT_W - 28, 56,
            { kind = "select_item", item = item.id },
            {
                selected = item.selected,
                title_color = not item.applicable and C.dim or item.selected and C.gold or C.text,
                sub_color = not item.applicable and C.dim or nil,
            })
        item_y = item_y + 61
    end

    local material_controls = snapshot.material_mode or snapshot.asset_material_selected

    if material_controls then
        self:_text(loc("ui_material_target"), RIGHT_X + 16, TOP_Y + 624, 52, 24, 10, C.dim)
    end

    -- A selected mesh replaces the slot material target.
    if material_controls and snapshot.mesh_target_label then
        self:_text(snapshot.mesh_target_label, RIGHT_X + 72, TOP_Y + 624, 320, 24, 10, C.gold, "center")
    elseif material_controls then
        self:_button(
            loc("ui_previous_page"),
            "",
            RIGHT_X + 72,
            TOP_Y + 622,
            26,
            26,
            { kind = "cycle_material_target", delta = -1 },
            {
                align = "center",
                compact = true,
                disabled = #(snapshot.material_targets or {}) <= 1,
            }
        )
        self:_text(snapshot.material_target_label, RIGHT_X + 102, TOP_Y + 624, 258, 24, 10, C.gold, "center")
        self:_button(
            loc("ui_next_page"),
            "",
            RIGHT_X + 364,
            TOP_Y + 622,
            28,
            26,
            { kind = "cycle_material_target", delta = 1 },
            {
                align = "center",
                compact = true,
                disabled = #(snapshot.material_targets or {}) <= 1,
            }
        )
    end

    if material_controls then
        self:_button(
            loc("ui_toggle_material"),
            "",
            RIGHT_X + 16,
            TOP_Y + 652,
            180,
            36,
            { kind = "wear_item" },
            {
                align = "center",
                font_size = 10,
                disabled = snapshot.selected_item == nil or not snapshot.selected_item_applicable,
            }
        )
        self:_button(
            loc("ui_clear_materials"),
            "",
            RIGHT_X + 202,
            TOP_Y + 652,
            190,
            36,
            { kind = "clear_materials" },
            {
                align = "center",
                font_size = 10,
                title_color = C.red,
                disabled = #(snapshot.selected_materials or {}) == 0,
            }
        )
    elseif snapshot.node_mode then
        self:_button(
            loc("ui_use_node"),
            "",
            RIGHT_X + 16,
            TOP_Y + 652,
            118,
            36,
            { kind = "wear_item" },
            {
                align = "center",
                font_size = 9,
                disabled = snapshot.selected_item == nil or not snapshot.selected_item_applicable,
            }
        )
        self:_button(
            loc("ui_node_default"),
            "",
            RIGHT_X + 140,
            TOP_Y + 652,
            118,
            36,
            { kind = "reset_attach_node" },
            {
                align = "center",
                font_size = 9,
                disabled = snapshot.selected_attach_node == nil,
            }
        )
        self:_button(
            loc("ui_node_skeleton"),
            "",
            RIGHT_X + 264,
            TOP_Y + 652,
            128,
            36,
            { kind = "toggle_node_skeleton" },
            {
                align = "center",
                font_size = 8,
                selected = snapshot.node_skeleton_visible,
            }
        )
    else
        self:_button(
            loc("ui_wear"),
            "",
            RIGHT_X + 16,
            TOP_Y + 652,
            92,
            36,
            { kind = "wear_item" },
            {
                align = "center",
                font_size = 11,
                disabled = snapshot.selected_item == nil or not snapshot.selected_item_applicable,
            }
        )
        self:_button(
            loc("ui_empty"),
            "",
            RIGHT_X + 114,
            TOP_Y + 652,
            82,
            36,
            { kind = "empty_slot" },
            { align = "center", font_size = 11 }
        )
        self:_button(
            snapshot.selected_hidden and loc("ui_show") or loc("ui_hide"),
            "",
            RIGHT_X + 202,
            TOP_Y + 652,
            82,
            36,
            { kind = "hide_slot" },
            {
                align = "center",
                font_size = 11,
                title_color = C.red,
            }
        )
        self:_button(
            loc("ui_restore"),
            "",
            RIGHT_X + 290,
            TOP_Y + 652,
            102,
            36,
            { kind = "restore_slot" },
            { align = "center", font_size = 10 }
        )
        self:_button(
            loc("ui_clone_slot"),
            "",
            RIGHT_X + 290,
            TOP_Y + 700,
            102,
            32,
            { kind = "clone_slot" },
            { align = "center", font_size = 9 }
        )
        self:_button(
            loc("ui_copy_slot"),
            "",
            RIGHT_X + 290,
            TOP_Y + 736,
            102,
            30,
            { kind = "copy_slot" },
            { align = "center", font_size = 9 }
        )
        self:_button(
            loc("ui_paste_extra"),
            "",
            RIGHT_X + 290,
            TOP_Y + 770,
            102,
            30,
            { kind = "paste_slot_extra" },
            { align = "center", font_size = 9, disabled = snapshot.clipboard_label == nil }
        )
        self:_button(
            loc("ui_paste_into"),
            "",
            RIGHT_X + 290,
            TOP_Y + 804,
            102,
            30,
            { kind = "paste_slot_into" },
            { align = "center", font_size = 9, disabled = snapshot.clipboard_label == nil }
        )
    end
    self:_rule(RIGHT_X + 16, TOP_Y + 700, RIGHT_W - 150)
    local selected_heading = material_controls
        and loc("ui_selected_materials")
        or snapshot.node_mode and loc("ui_selected_node")
        or loc("ui_selected_piece")
    local selected_materials = snapshot.selected_materials or {}
    local details = material_controls
        and (#selected_materials > 0
            and table.concat(selected_materials, "\n")
            or loc("ui_no_material_overrides"))
        or snapshot.node_mode and (snapshot.preview_attach_node or loc("ui_node_default"))
        or details_text(snapshot.selected_details, snapshot.show_authored_slots)

    self:_text(selected_heading, RIGHT_X + 16, TOP_Y + 710, RIGHT_W - 150, 22, 15, C.gold)
    self:_text(details, RIGHT_X + 16, TOP_Y + 735, RIGHT_W - 150, 165, 11, C.dim)

    if show_asset_slot then
        self:_selector_row(
            snapshot.asset_slot_label,
            visual_panel_y,
            { kind = "cycle_asset_slot", delta = -1 },
            { kind = "cycle_asset_slot", delta = 1 },
            {
                title_color = C.gold,
                toggle_action = { kind = "type_asset_slot" },
                toggle_label = "+",
                toggle_enabled = snapshot.can_type_asset_slot,
                toggle_disabled = not snapshot.can_type_asset_slot,
            }
        )
    elseif show_mask_controls then
        local row_y = visual_panel_y

        for i = 1, #snapshot.mask_rows do
            local row = snapshot.mask_rows[i]
            local option_disabled = not row.enabled or row.option_count <= 1
            local mode_action = i == #snapshot.mask_rows and snapshot.can_switch_visual_options
                and { kind = "cycle_visual_options_mode" } or nil
            local label = string.format("%s: %s", row.field_label, row.value_label)

            self:_selector_row(
                label,
                row_y,
                { kind = "cycle_mask_value", field = row.field, delta = -1 },
                { kind = "cycle_mask_value", field = row.field, delta = 1 },
                {
                    left_disabled = option_disabled,
                    mode_action = mode_action,
                    mode_label = "V",
                    right_disabled = option_disabled,
                    title_color = row.enabled and C.green or C.dim,
                    toggle_action = { kind = "toggle_mask_field", field = row.field },
                    toggle_disabled = not row.can_toggle,
                    toggle_enabled = row.enabled,
                    toggle_label = row.enabled and "X" or "",
                }
            )
            row_y = row_y + VISUAL_ROW_H + VISUAL_ROW_GAP
        end
    elseif show_variant_controls then
        local row_y = visual_panel_y
        local visual_mode_action = snapshot.can_switch_visual_options
            and { kind = "cycle_visual_options_mode" } or nil

        if snapshot.can_switch_variant_controls then
            local mode_label = snapshot.variant_control_mode == "visibility"
                and loc("ui_visibility_group") or loc("ui_variant_family")
            local mode_action = { kind = "cycle_variant_control_mode" }

            self:_selector_row(mode_label, row_y, mode_action, mode_action, {
                title_color = C.gold,
            })
            row_y = row_y + VISUAL_ROW_H + VISUAL_ROW_GAP
        end

        if snapshot.variant_control_mode ~= "visibility"
            and snapshot.variant_family_count > 0 then
            local family_disabled = snapshot.variant_family_count <= 1

            self:_selector_row(
                tostring(snapshot.variant_family_name or NONE),
                row_y,
                { kind = "cycle_variant_family", delta = -1 },
                { kind = "cycle_variant_family", delta = 1 },
                {
                    left_disabled = family_disabled,
                    right_disabled = family_disabled,
                    title_color = C.gold,
                }
            )
            row_y = row_y + VISUAL_ROW_H + VISUAL_ROW_GAP
            self:_selector_row(
                tostring(snapshot.variant_family_value or loc("ui_variant_authored_default")),
                row_y,
                { kind = "cycle_variant_option", delta = -1 },
                { kind = "cycle_variant_option", delta = 1 },
                {
                    mode_action = visual_mode_action,
                    mode_label = "M",
                    title_color = C.text,
                }
            )
        elseif snapshot.visibility_group_count > 0 then
            local group_disabled = snapshot.visibility_group_count <= 1
            local group_state = snapshot.visibility_group_value == nil
                and loc("ui_variant_authored_default")
                or snapshot.visibility_group_value and loc("ui_variant_on") or loc("ui_variant_off")

            self:_selector_row(
                tostring(snapshot.visibility_group_name or NONE),
                row_y,
                { kind = "cycle_visibility_group", delta = -1 },
                { kind = "cycle_visibility_group", delta = 1 },
                {
                    left_disabled = group_disabled,
                    right_disabled = group_disabled,
                    title_color = C.gold,
                }
            )
            row_y = row_y + VISUAL_ROW_H + VISUAL_ROW_GAP
            self:_selector_row(
                tostring(group_state),
                row_y,
                { kind = "cycle_visibility_value", delta = -1 },
                { kind = "cycle_visibility_value", delta = 1 },
                {
                    mode_action = visual_mode_action,
                    mode_label = "M",
                    title_color = C.text,
                }
            )
        end
    end

    -- Preview / staged slots
    self:_text(loc("ui_character_preview"), CENTER_X + 18, HEADER_Y + 10, 280, 34, 20, C.gold)
    self:_text(loc("ui_selected_slot", tostring(snapshot.selected_slot_label)), CENTER_X + 300, HEADER_Y + 10, 310, 34, 16, C.text)
    self:_button(
        loc("ui_inspect"),
        "",
        CENTER_X + CENTER_W - 404,
        HEADER_Y + 11,
        86,
        30,
        { kind = "toggle_inspect" },
        {
            align = "center",
            font_size = 11,
            title_color = C.gold,
        }
    )
    self:_button(
        loc("ui_camera_full"),
        "",
        CENTER_X + CENTER_W - 310,
        HEADER_Y + 11,
        64,
        30,
        { kind = "_camera", camera = "full" },
        {
            align = "center",
            font_size = 12,
            selected = snapshot.camera_focus == "full",
        }
    )
    self:_button(
        loc("ui_camera_head"),
        "",
        CENTER_X + CENTER_W - 240,
        HEADER_Y + 11,
        64,
        30,
        { kind = "_camera", camera = "head" },
        {
            align = "center",
            font_size = 12,
            selected = snapshot.camera_focus == "head",
        }
    )
    self:_button(
        loc("ui_camera_torso"),
        "",
        CENTER_X + CENTER_W - 170,
        HEADER_Y + 11,
        64,
        30,
        { kind = "_camera", camera = "torso" },
        {
            align = "center",
            font_size = 12,
            selected = snapshot.camera_focus == "torso",
        }
    )
    self:_button(
        loc("ui_camera_legs"),
        "",
        CENTER_X + CENTER_W - 100,
        HEADER_Y + 11,
        64,
        30,
        { kind = "_camera", camera = "legs" },
        {
            align = "center",
            font_size = 12,
            selected = snapshot.camera_focus == "legs",
        }
    )

    local slot_entries = snapshot.slots or {}
    local slot_count = #slot_entries
    local left_count = math.ceil(slot_count * 0.5)
    local extra_page = (snapshot.slot_page or 1) > 1
    local vertical_span = extra_page and 580 or 660

    for i = 1, slot_count do
        local slot = slot_entries[i]
        local is_left = i <= left_count
        local row = is_left and i or (i - left_count)
        local row_count = is_left and left_count or math.max(slot_count - left_count, 1)
        local spacing = row_count > 1 and math.min(extra_page and 62 or 70, vertical_span / (row_count - 1)) or 70
        local button_height = extra_page
            and math.max(42, math.min(58, spacing - 5))
            or math.max(60, math.min(70, spacing - 5))
        local position = {
            is_left and 450 or 1250,
            145 + (row - 1) * spacing,
        }

        local state = {
            selected = slot.selected,
            changed = slot.changed,
            hidden = slot.hidden,
            title_color = slot.hidden and C.red or slot.changed and C.gold or slot.inherited and C.green or C.text,
            sub_color = slot.hidden and C.red or C.dim,
            font_size = button_height < 50 and 11 or 13,
            sub_size = button_height < 50 and 9 or 10,
        }
        self:_button(slot.label, slot.item_label, position[1], position[2], 220, button_height,
            { kind = "select_slot", slot = slot.id }, state)
    end

    if snapshot.can_edit_extra_transform then
        local xyz_scale = snapshot.selected_extra_transform.xyz_scale == true

        self:_text(loc("ui_extra_transform"), CENTER_X + 178, 798, 170, 24, 12, C.gold)
        self:_button(loc("ui_extra_transform_reset"), "", CENTER_X + 330, 797, 82, 24,
            { kind = "reset_extra_transform" },
            { align = "center", compact = true, font_size = 8, title_color = C.red })

        for i = 1, #TRANSFORM_FIELDS do
            local spec = TRANSFORM_FIELDS[i]
            local field_visible = spec.scale_mode == nil
                or spec.scale_mode == "xyz" and xyz_scale
                or spec.scale_mode == "uniform" and not xyz_scale

            if field_visible then
                if spec.scale_mode == "xyz" then
                    self:_text(spec.label, spec.x + 16, spec.y, spec.input_x - spec.x - 18, 26, 10, C.dim, "center")
                else
                    self:_button("-", "", spec.x, spec.y, 26, 26,
                        { kind = "adjust_extra_transform", field = spec.field, delta = -spec.delta },
                        { align = "center", compact = true, font_size = 14 })
                    self:_text(spec.label, spec.x + 28, spec.y, spec.input_x - spec.x - 30, 26, 10, C.dim, "center")
                    self:_button("+", "", spec.x + spec.width - 26, spec.y, 26, 26,
                        { kind = "adjust_extra_transform", field = spec.field, delta = spec.delta },
                        { align = "center", compact = true, font_size = 14 })
                end
            end
        end

        -- The first slot page fills this corner with slot buttons
        if snapshot.can_use_gizmo and snapshot.slot_page > 1 then
            local pivot = snapshot.selected_extra_transform.pivot

            for i = 1, #GIZMO_MODES do
                local entry = GIZMO_MODES[i]

                self:_button(loc(entry.label), "", CENTER_X + 8 + (i - 1) * 56, 797, 52, 24,
                    { kind = "gizmo_mode", mode = entry.mode },
                    { align = "center", compact = true, font_size = 8, selected = snapshot.gizmo_mode == entry.mode })
            end

            self:_button(pivot and "X" or "", "", CENTER_X + 8, 827, 24, 24,
                { kind = "toggle_extra_pivot" },
                { align = "center", compact = true, font_size = 11, selected = pivot })
            self:_text(loc("ui_extra_item_pivot"), CENTER_X + 38, 827, 130, 24, 9, pivot and C.gold or C.dim, "left")

            local gizmos = snapshot.gizmos_visible

            self:_button(gizmos and "X" or "", "", CENTER_X + 8, 857, 24, 24,
                { kind = "toggle_gizmos" },
                { align = "center", compact = true, font_size = 11, selected = gizmos })
            self:_text(loc("ui_gizmos"), CENTER_X + 38, 857, 130, 24, 9, gizmos and C.gold or C.dim, "left")
        end
    end
    self:_text(loc("ui_opacity_label"), VISUAL_PANEL_X - 186, 895, 96, 30, 10, C.dim, "right")

    self:_button(loc("ui_previous_page"), "", CENTER_X + 18, 895, 30, 30,
        { kind = "slot_page", delta = -1 }, { align = "center", compact = true, disabled = snapshot.slot_page_count <= 1 })
    self:_text(string.format("%d / %d", snapshot.slot_page, snapshot.slot_page_count), CENTER_X + 54, 895, 70, 30, 11, C.dim, "center")
    self:_button(loc("ui_next_page"), "", CENTER_X + 130, 895, 30, 30,
        { kind = "slot_page", delta = 1 }, { align = "center", compact = true, disabled = snapshot.slot_page_count <= 1 })
    self:_button(
        loc("ui_remove_all_extra_slots"),
        "",
        EXTRA_ACTION_X,
        895,
        132,
        30,
        { kind = "remove_all_extra_slots" },
        {
            align = "center",
            font_size = 10,
            title_color = C.red,
            disabled = not snapshot.can_remove_all_extra_slots,
        }
    )
    self:_button(loc("ui_add_extra_slot"), "", CENTER_X + CENTER_W - 282, 895, 126, 30,
        { kind = "add_extra_slot" }, { align = "center", font_size = 11 })

    if snapshot.can_toggle_extra_xyz_scale then
        local xyz_scale = snapshot.selected_extra_transform.xyz_scale == true
        self:_button(xyz_scale and "X" or "", "", CENTER_X + CENTER_W - 282, 834, 24, 24,
            { kind = "toggle_extra_xyz_scale" },
            { align = "center", compact = true, font_size = 11, selected = xyz_scale })
        self:_text(loc("ui_extra_xyz_scale"), CENTER_X + CENTER_W - 252, 834, 120, 24, 9,
            xyz_scale and C.gold or C.dim, "left")
    end

    if snapshot.can_toggle_extra_first_person then
        local first_person_enabled = snapshot.selected_extra_transform.first_person == true
        self:_button(first_person_enabled and "X" or "", "", CENTER_X + CENTER_W - 150, 834, 24, 24,
            { kind = "toggle_extra_first_person" },
            { align = "center", compact = true, font_size = 11, selected = first_person_enabled })
        self:_text(loc("ui_extra_first_person"), CENTER_X + CENTER_W - 120, 834, 120, 24, 9,
            first_person_enabled and C.gold or C.dim, "left")
    end

    if snapshot.can_toggle_extra_transform then
        local transform_enabled = snapshot.selected_extra_transform.enabled == true
        self:_button(transform_enabled and "X" or "", "", CENTER_X + CENTER_W - 282, 864, 24, 24,
            { kind = "toggle_extra_transform" },
            { align = "center", compact = true, font_size = 11, selected = transform_enabled })
        self:_text(loc("ui_extra_transform"), CENTER_X + CENTER_W - 252, 864, 96, 24, 9,
            transform_enabled and C.gold or C.dim, "left")
    end

    if snapshot.can_toggle_extra_transform_deform then
        local deform_enabled = snapshot.selected_extra_transform.deform ~= false
        self:_button(deform_enabled and "X" or "", "", CENTER_X + CENTER_W - 150, 864, 24, 24,
            { kind = "toggle_extra_transform_deform" },
            { align = "center", compact = true, font_size = 11, selected = deform_enabled })
        self:_text(loc("ui_extra_transform_deform"), CENTER_X + CENTER_W - 120, 864, 120, 24, 9,
            deform_enabled and C.gold or C.dim, "left")
    end

    self:_button(
        loc("ui_remove_extra_slot"),
        "",
        CENTER_X + CENTER_W - 150,
        895,
        132,
        30,
        { kind = "remove_extra_slot" },
        {
            align = "center",
            font_size = 10,
            title_color = C.red,
            disabled = not snapshot.can_remove_extra_slot,
        }
    )

    self:_rebuild_bottom_bar(snapshot)
end

-- Undo, apply and the look code; the same on every screen
NPCLookStudioView._rebuild_bottom_bar = function(self, snapshot)
    local by = FOOTER_Y + 18

    self:_button(
        loc("ui_undo"),
        "",
        PAD + 18,
        by,
        82,
        34,
        { kind = "undo" },
        { align = "center", disabled = not snapshot.can_undo }
    )
    self:_button(
        loc("ui_redo"),
        "",
        PAD + 106,
        by,
        82,
        34,
        { kind = "redo" },
        { align = "center", disabled = not snapshot.can_redo }
    )
    self:_button(
        loc("ui_revert_stage"),
        "",
        PAD + 194,
        by,
        126,
        34,
        { kind = "revert_stage" },
        { align = "center", font_size = 12 }
    )
    self:_button(
        snapshot.all_hidden and loc("ui_full_show") or loc("ui_full_hide"),
        "",
        PAD + 326,
        by,
        104,
        34,
        { kind = "full_hide" },
        {
            align = "center",
            font_size = 12,
            title_color = C.red,
        }
    )

    self:_text(snapshot.feedback or "", PAD + 458, by, 590, 34, 14, C.text, "center")

    self:_button(
        loc("ui_refresh_live"),
        "",
        W - PAD - 458,
        by,
        116,
        34,
        { kind = "refresh_player" },
        { align = "center", font_size = 12 }
    )
    self:_button(
        loc("ui_reset_player"),
        "",
        W - PAD - 336,
        by,
        116,
        34,
        { kind = "reset_player" },
        {
            align = "center",
            font_size = 12,
            title_color = C.red,
        }
    )
    self:_button(
        loc("ui_apply_player"),
        "",
        W - PAD - 214,
        by,
        192,
        34,
        { kind = "commit" },
        {
            align = "center",
            font_size = 14,
            title_color = snapshot.dirty_count > 0 and C.gold or C.green,
        }
    )

    self:_text(loc("ui_look_code"), PAD + 20, FOOTER_Y + 65, 100, 32, 12, C.gold)
    self:_button(
        loc("ui_load_stage"),
        "",
        PAD + 1320,
        FOOTER_Y + 65,
        120,
        32,
        { kind = "_load_code" },
        { align = "center", font_size = 11 }
    )
    self:_button(
        loc("ui_copy_stage"),
        "",
        PAD + 1446,
        FOOTER_Y + 65,
        120,
        32,
        { kind = "copy_code" },
        { align = "center", font_size = 11 }
    )
    self:_rebuild_preset_confirmation()
end

-- A failed snapshot keeps the last one on screen; the first one has to succeed
NPCLookStudioView._refresh_snapshot = function(self)
    local api = self:_api()

    if not api.available() then
        return false, loc("error_snapshot_bridge")
    end

    local snapshot, err = api.snapshot()

    if not snapshot then
        local message = tostring(err)

        util.report_once(self, "_last_snapshot_error", message, function()
            mod:error("Studio snapshot failed: %s", message)
        end)

        if not self._snapshot then
            error(message)
        end

        self._snapshot.feedback = loc("feedback_snapshot_failed", message)

        return false, message
    end

    util.report_once(self, "_last_snapshot_error", nil)
    self._snapshot = snapshot

    local search_content = self:_input_content("search_input")

    if not search_content or not search_content.is_writing then
        self:_set_search_text(snapshot.item_search, false)
    end

    return true
end

NPCLookStudioView.on_enter = function(self)
    NPCLookStudioView.super.on_enter(self)
    self:_read_text_settings()
    self:_clear_rebuild_error()

    local ok, err = xpcall(function()
        local api = self:_api()

        if not api.active() and not api.begin(self._preview_player) then
            error("Session setup was refused")
        end

        if not api.attach_view(VIEW_NAME) then
            error("Studio session ownership unavailable")
        end

        self._session_attached = true
        self:_refresh_snapshot()
        self:_rebuild_safe()
    end, util.traceback)

    if not ok then
        self:_reset_pools()
        self:_set_rebuild_error(err)
        mod:error("Studio startup failed: %s", tostring(err))
    end
end

NPCLookStudioView.update = function(self, dt, t, input_service)
    local api = self:_api()

    api.set_preview_input(input_service, self:_pointer_over_ui())

    local search_content = self:_input_content("search_input")
    local look_code_content = self:_input_content("look_code_input")
    local preset_name_content = self:_input_content("preset_name_input")
    local opacity_content = self:_focused_opacity_input()
    local pressed_global

    if self:_input_was_pressed(search_content) then
        pressed_global = search_content
        self:_deactivate_input(look_code_content)
        self:_deactivate_input(preset_name_content)
        self:_deactivate_input(opacity_content)
        self:_stop_transform_inputs()
    elseif self:_input_was_pressed(look_code_content) then
        pressed_global = look_code_content
        self:_deactivate_input(search_content)
        self:_deactivate_input(preset_name_content)
        self:_deactivate_input(opacity_content)
        self:_stop_transform_inputs()
    elseif self:_input_was_pressed(preset_name_content) then
        pressed_global = preset_name_content
        self:_deactivate_input(search_content)
        self:_deactivate_input(look_code_content)
        self:_deactivate_input(opacity_content)
        self:_stop_transform_inputs()
    elseif self:_input_was_pressed(opacity_content) then
        pressed_global = opacity_content
        self:_deactivate_input(search_content)
        self:_deactivate_input(look_code_content)
        self:_deactivate_input(preset_name_content)
        self:_stop_transform_inputs()
    end

    local transform_spec, transform_content = self:_active_transform_input()
    local search_text = search_content and tostring(search_content.input_text or "") or ""

    if transform_content then
        self:_deactivate_input(search_content)
        self:_deactivate_input(look_code_content)
        self:_deactivate_input(preset_name_content)
        self:_deactivate_input(opacity_content)
    elseif not pressed_global then
        if opacity_content and opacity_content.is_writing then
            self:_deactivate_input(search_content)
            self:_deactivate_input(look_code_content)
            self:_deactivate_input(preset_name_content)
            self:_stop_transform_inputs()
        elseif look_code_content and look_code_content.is_writing then
            self:_deactivate_input(search_content)
            self:_deactivate_input(preset_name_content)
            self:_deactivate_input(opacity_content)
            self:_stop_transform_inputs()
        elseif preset_name_content and preset_name_content.is_writing then
            self:_deactivate_input(search_content)
            self:_deactivate_input(look_code_content)
            self:_deactivate_input(opacity_content)
            self:_stop_transform_inputs()
        elseif search_content and search_content.is_writing then
            self:_deactivate_input(look_code_content)
            self:_deactivate_input(preset_name_content)
            self:_deactivate_input(opacity_content)
            self:_stop_transform_inputs()
        end
    end

    if input_service and input_service:get("left_pressed") and not self:_input_hotspot_hovered() then
        local opacity_changed = self:_commit_opacity_input(api)
        self:_stop_all_inputs()
        transform_spec, transform_content = nil, nil

        if opacity_changed then
            self:_refresh_snapshot()
            self:_rebuild_safe()
        end
    end

    if transform_spec and transform_content then
        local transform_text = tostring(transform_content.input_text or "")

        if transform_text ~= self._last_transform_text[transform_spec.field] then
            self._last_transform_text[transform_spec.field] = transform_text
            local transform_value = tonumber(transform_text)

            if transform_value then
                self:_dispatch_action(api, {
                    kind = "set_extra_transform",
                    field = transform_spec.field,
                    value = transform_value,
                })
                self:_refresh_snapshot()
                self:_rebuild_safe()
            end
        end
    end

    if search_content and search_text ~= self._last_search_text then
        self._last_search_text = search_text

        self:_dispatch_action(api, { kind = "set_search", query = search_text })

        self:_refresh_snapshot()
        self:_rebuild_safe()
    end

    local report_revision = api.report_revision()

    if report_revision and report_revision ~= self._report_revision then
        self._report_revision = report_revision
        self:_refresh_snapshot()
        self:_rebuild_safe()
    end

    if self._ui_failed
        and self._rebuild_retry.attempts < util.RETRY_LIMIT
        and util.retry_due(self._rebuild_retry, dt) then
        self:_refresh_snapshot()
        self:_rebuild_safe()
    end

    if self._preset_confirmation and input_service and input_service:get("confirm_pressed") then
        local confirmation = self._preset_confirmation

        self:_clear_preset_confirmation()
        self:_dispatch_action(api, confirmation.action)

        if confirmation.action.kind == "delete_player_preset" then
            self:_set_input_text("preset_name_input", "", true)
        end

        self:_refresh_snapshot()
        self:_rebuild_safe()

        return NPCLookStudioView.super.update(self, dt, t, input_service)
    end

    if input_service and input_service:get("confirm_pressed") then
        if opacity_content and opacity_content.is_writing then
            local opacity_changed = self:_commit_opacity_input(api)

            if opacity_changed then
                self:_refresh_snapshot()
            end

            self:_rebuild_safe()
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif transform_content then
            self:_deactivate_input(transform_content)
            self:_refresh_snapshot()
            self:_rebuild_safe()
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif look_code_content and look_code_content.is_writing then
            self:_submit_look_code(api)
            self:_refresh_snapshot()
            self:_rebuild_safe()
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif preset_name_content and preset_name_content.is_writing then
            local name = tostring(preset_name_content.input_text or "")

            self:_deactivate_input(preset_name_content)
            self:_open_preset_confirmation({
                kind = "save_player_preset",
                name = name,
            }, name)
            self:_rebuild_safe()

            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif search_content and search_content.is_writing then
            self:_deactivate_input(search_content)
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        end
    end

    if input_service and input_service:get("back") then
        if self._preset_confirmation then
            self:_clear_preset_confirmation()
            self:_rebuild_safe()

            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif opacity_content and opacity_content.is_writing then
            self:_cancel_opacity_input()
            self:_rebuild_safe()
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif transform_content then
            self:_deactivate_input(transform_content)
            self:_refresh_snapshot()
            self:_rebuild_safe()
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif look_code_content and look_code_content.is_writing then
            self:_deactivate_input(look_code_content)
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif preset_name_content and preset_name_content.is_writing then
            self:_deactivate_input(preset_name_content)
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif search_content and search_content.is_writing then
            self:_deactivate_input(search_content)
            return NPCLookStudioView.super.update(self, dt, t, input_service)
        elseif self._snapshot and self._snapshot.inspect_mode then
            self:_dispatch_action(api, { kind = "toggle_inspect" })
            self:_refresh_snapshot()
            self:_rebuild_safe()
        else
            close_view(VIEW_NAME)
        end

        return NPCLookStudioView.super.update(self, dt, t, input_service)
    end

    local clicked

    for i = 1, #(self._actions or {}) do
        local widget = self._actions[i]
        local content = widget and widget.content
        local hotspot = type(content) == "table" and content.hotspot or nil

        if type(hotspot) == "table" and hotspot.on_pressed then
            hotspot.on_pressed = false

            if not content.disabled then
                clicked = content._action
                break
            end
        end
    end

    if clicked then
        local opacity_changed = self:_commit_opacity_input(api)

        if opacity_changed then
            self:_refresh_snapshot()
        end

        if search_content then
            self:_deactivate_input(search_content)
        end

        if look_code_content then
            self:_deactivate_input(look_code_content)
        end

        if preset_name_content then
            self:_deactivate_input(preset_name_content)
        end

        if opacity_content then
            self:_deactivate_input(opacity_content)
        end

        self:_stop_transform_inputs()

        if clicked.kind == "_cancel_preset_confirmation" then
            self:_clear_preset_confirmation()
            self:_rebuild_safe()
        elseif clicked.kind == "_confirm_preset_confirmation" then
            local confirmation = self._preset_confirmation

            self:_clear_preset_confirmation()

            if confirmation then
                self:_dispatch_action(api, confirmation.action)

                if confirmation.action.kind == "delete_player_preset" then
                    self:_set_input_text("preset_name_input", "", true)
                end
            end

            self:_refresh_snapshot()
            self:_rebuild_safe()
        elseif clicked.kind == "_close" then
            close_view(VIEW_NAME)
        elseif clicked.kind == "_load_code" then
            self:_submit_look_code(api)
            self:_refresh_snapshot()
            self:_rebuild_safe()
        elseif clicked.kind == "_clear_search" then
            self:_set_search_text("", false)

            self:_dispatch_action(api, { kind = "set_search", query = "" })

            self:_refresh_snapshot()
            self:_rebuild_safe()
        elseif clicked.kind == "_camera" then
            self:_dispatch_action(api, { kind = "camera_focus", camera = clicked.camera })
            self:_refresh_snapshot()
            self:_rebuild_safe()
        elseif clicked.kind == "_save_player_preset" then
            local name = preset_name_content and tostring(preset_name_content.input_text or "") or ""

            self:_open_preset_confirmation({
                kind = "save_player_preset",
                name = name,
            }, name)
            self:_rebuild_safe()
        elseif clicked.kind == "delete_player_preset" then
            local name = self._snapshot and self._snapshot.selected_preset or ""

            self:_open_preset_confirmation(clicked, name)
            self:_rebuild_safe()
        else
            self:_dispatch_action(api, clicked)

            if clicked.kind == "select_preset" then
                self:_set_input_text("preset_name_input", clicked.preset, true)
            end

            self:_refresh_snapshot()
            self:_rebuild_safe()
        end
    end

    return NPCLookStudioView.super.update(self, dt, t, input_service)
end

NPCLookStudioView.draw = function(self, dt, t, input_service, layer)
    local ok, err = xpcall(function()
        NPCLookStudioView.super.draw(self, dt, t, input_service, layer)
    end, util.traceback)

    if ok then
        util.report_once(self, "_last_draw_error", nil)
        return
    end

    local message = tostring(err or loc("generic_unknown_error"))
    util.report_once(self, "_last_draw_error", message, function(new_message)
        mod:error("Studio draw failed: %s", new_message)
    end)
    self:_set_rebuild_error(message)

    xpcall(function()
        local render_settings = self._render_settings or {}
        local render_scale = self._render_scale or 1
        render_settings.start_layer = layer or 1
        render_settings.scale = render_scale
        render_settings.inverse_scale = render_scale ~= 0 and 1 / render_scale or 1

        UIRenderer.begin_pass(self._ui_renderer, self._ui_scenegraph, input_service, dt, render_settings)

        local frame = self:_widget("frame")
        local rebuild_error = self:_widget("rebuild_error")

        if frame then
            UIWidget.draw(frame, self._ui_renderer)
        end
        if rebuild_error then
            UIWidget.draw(rebuild_error, self._ui_renderer)
        end

        UIRenderer.end_pass(self._ui_renderer)
    end, util.traceback)
end

NPCLookStudioView.on_exit = function(self)
    -- Exit runs during game state changes too, so one failed step must not stop the rest
    local function cleanup(label, fn, ...)
        local ok, err = pcall(fn, ...)

        if not ok then
            mod:warning("Studio cleanup failed (%s): %s", label, tostring(err))
        end
    end

    local api = self:_api()

    cleanup("release preview input", api.set_preview_input, nil)

    if self._session_attached then
        cleanup("detach studio session", api.detach_view, VIEW_NAME)
        self._session_attached = false
    end

    local ui_manager = Managers.ui

    if ui_manager and ui_manager:view_active(PREVIEW_VIEW_NAME) then
        cleanup("close preview", ui_manager.close_view, ui_manager, PREVIEW_VIEW_NAME)
    end

    cleanup("finish session", api.finish)

    NPCLookStudioView.super.on_exit(self)
end

return NPCLookStudioView
