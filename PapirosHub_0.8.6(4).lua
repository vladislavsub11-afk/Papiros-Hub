--[[
  PAPIROS HUB — single-file foundation
  Version: 0.8.6
  Runtime target: Roblox client UI / executor-style Lua environment
  NOTE:
    This file implements the mobile UI, tabs, local settings, notifications,
    feature lifecycle, mutual-exclusion for movement tasks, and STOP controls.
    It does NOT contain Blox Fruits automation, remote-event abuse, anti-cheat
    bypasses, or game-specific farming/combat/teleport routines.
]]

local VERSION = "0.8.6"
local HUB_NAME = "PAPIROS HUB"

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")
local HttpService = game:GetService("HttpService")

-- Clean up both the previous project identity and the current one.
-- This prevents an older 0.8.5 window from surviving the rename.
for _, legacyName in ipairs({"SealzHub", "PapirosHub"}) do
    pcall(function()
        local previous = _G[legacyName]
        if type(previous) == "table" and type(previous.Cleanup) == "function" then
            previous.Cleanup("Re-executed")
        end
    end)
end

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
    error("Papiros Hub: LocalPlayer is unavailable; run this from a client session.")
end

local ParentGui = CoreGui

-- Resolve the UI parent first, then remove an older copy from that same parent.
local hasCustomParent = pcall(function()
    if type(gethui) == "function" then
        local hui = gethui()
        if hui then ParentGui = hui end
    end
end)

if not hasCustomParent or not ParentGui then
    ParentGui = nil
end

if not ParentGui then
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if playerGui then
        ParentGui = playerGui
    else
        error("Papiros Hub: no supported GUI parent is available.")
    end
end

for _, guiName in ipairs({"SealzHub", "PapirosHub"}) do
    pcall(function()
        local old = ParentGui:FindFirstChild(guiName)
        if old then old:Destroy() end
    end)
end

local COLORS = {
    Background = Color3.fromRGB(13, 11, 20),
    Panel = Color3.fromRGB(22, 18, 33),
    Panel2 = Color3.fromRGB(30, 24, 44),
    Accent = Color3.fromRGB(153, 76, 255),
    Accent2 = Color3.fromRGB(95, 45, 170),
    Text = Color3.fromRGB(245, 240, 255),
    Muted = Color3.fromRGB(160, 150, 178),
    Good = Color3.fromRGB(90, 220, 150),
    Bad = Color3.fromRGB(255, 105, 125),
    Stroke = Color3.fromRGB(76, 55, 105),
}

local Connections = {}
local CleanedUp = false
local RootGui = nil

-- Local stability monitor. This is diagnostic/error containment only;
-- it does not inspect, hide from, or bypass any game's anti-cheat systems.
local Protection = {
    Enabled = true,
    ErrorCount = 0,
    MaxLogEntries = 25,
    Log = {},
    LastError = nil,
}

function Protection:Record(source, message)
    self.ErrorCount += 1
    local entry = {
        Source = tostring(source or "Unknown"),
        Message = tostring(message or "Unknown error"),
        Time = os.clock(),
    }
    self.LastError = entry
    table.insert(self.Log, entry)
    if #self.Log > self.MaxLogEntries then
        table.remove(self.Log, 1)
    end
    warn("Papiros Protection [" .. entry.Source .. "]: " .. entry.Message)
end

function Protection:Run(source, callback, ...)
    if not self.Enabled then return false, "Protection is disabled" end
    if type(callback) ~= "function" then
        self:Record(source, "Attempted to run a non-function callback")
        return false, "Invalid callback"
    end
    local ok, result = pcall(callback, ...)
    if not ok then
        self:Record(source, result)
        return false, result
    end
    return true, result
end

function Protection:GetSummary()
    return "Protection ON | recorded errors: " .. tostring(self.ErrorCount)
end

-- Roll back a partially built UI if any later instance/property setup fails.
local function rollbackBuild()
    for _, connection in ipairs(Connections) do
        pcall(function()
            if connection and connection.Connected then connection:Disconnect() end
        end)
    end
    table.clear(Connections)
    if RootGui then
        pcall(function() RootGui:Destroy() end)
        RootGui = nil
    end
end

local function create(className, props, parent)
    local obj
    local ok, err = pcall(function()
        obj = Instance.new(className)
        for k, v in pairs(props or {}) do
            obj[k] = v
        end
        obj.Parent = parent
    end)
    if not ok then
        Protection:Record("UI creation: " .. tostring(className), err)
        if obj then pcall(function() obj:Destroy() end) end
        rollbackBuild()
        error("Papiros Hub UI creation failed (" .. tostring(className) .. "): " .. tostring(err), 2)
    end
    return obj
end

local function corner(parent, radius)
    create("UICorner", {CornerRadius = UDim.new(0, radius or 10)}, parent)
end

local function stroke(parent, color, thickness, transparency)
    create("UIStroke", {
        Color = color or COLORS.Stroke,
        Thickness = thickness or 1,
        Transparency = transparency or 0.25,
    }, parent)
end

local function tween(obj, duration, props)
    local ok, result = pcall(function()
        local animation = TweenService:Create(
            obj,
            TweenInfo.new(duration or 0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
            props
        )
        animation:Play()
        return animation
    end)
    if ok then return result end
    Protection:Record("Tween", result)
    return nil
end

local notify

local function bind(signal, callback)
    if CleanedUp then return nil end
    local callbackFailures = 0
    local connectionOrError
    local ok, result = pcall(function()
        connectionOrError = signal:Connect(function(...)
            if CleanedUp then return end
            local callbackOk, callbackError = pcall(callback, ...)
            if callbackOk then
                callbackFailures = 0
                return
            end

            callbackFailures += 1
            Protection:Record("UI callback", callbackError)
            if callbackFailures >= 3 and connectionOrError then
                pcall(function() connectionOrError:Disconnect() end)
                Protection:Record("UI callback", "Listener disconnected after 3 consecutive errors")
            end
        end)
        return connectionOrError
    end)
    if not ok then
        Protection:Record("Connection setup", result)
        return nil
    end
    table.insert(Connections, connectionOrError)
    return connectionOrError
end

local ScreenGui = create("ScreenGui", {
    Name = "PapirosHub",
    ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, ParentGui)
RootGui = ScreenGui

local Scale = create("UIScale", {Scale = 1}, ScreenGui)
local cameraConnection

local function updateScale()
    if CleanedUp or not Scale or not Scale.Parent then return end
    local camera = workspace.CurrentCamera
    if not camera then return end
    local viewport = camera.ViewportSize
    local widthScale = viewport.X / 650
    local heightScale = viewport.Y / 440
    Scale.Scale = math.clamp(math.min(widthScale, heightScale, 1), 0.56, 1)
end

local function attachCamera(camera)
    if cameraConnection then
        pcall(function() cameraConnection:Disconnect() end)
        cameraConnection = nil
    end
    if camera then
        cameraConnection = bind(camera:GetPropertyChangedSignal("ViewportSize"), updateScale)
    end
    updateScale()
end

attachCamera(workspace.CurrentCamera)
bind(workspace:GetPropertyChangedSignal("CurrentCamera"), function()
    attachCamera(workspace.CurrentCamera)
end)

local Main = create("Frame", {
    Name = "Main",
    Size = UDim2.fromOffset(620, 410),
    Position = UDim2.new(0.5, -310, 0.5, -205),
    BackgroundColor3 = COLORS.Background,
    BorderSizePixel = 0,
}, ScreenGui)
corner(Main, 14)
stroke(Main, COLORS.Accent, 1.4, 0.12)

local Top = create("Frame", {
    Size = UDim2.new(1, 0, 0, 48),
    BackgroundColor3 = COLORS.Panel,
    BorderSizePixel = 0,
}, Main)
corner(Top, 14)

create("Frame", {
    Position = UDim2.new(0, 0, 1, -12),
    Size = UDim2.new(1, 0, 0, 12),
    BackgroundColor3 = COLORS.Panel,
    BorderSizePixel = 0,
}, Top)

local Title = create("TextLabel", {
    Position = UDim2.fromOffset(16, 0),
    Size = UDim2.new(1, -150, 1, 0),
    BackgroundTransparency = 1,
    Text = HUB_NAME .. "  •  v" .. VERSION,
    TextColor3 = COLORS.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 16,
    TextXAlignment = Enum.TextXAlignment.Left,
}, Top)

local Minimize = create("TextButton", {
    Position = UDim2.new(1, -82, 0, 8),
    Size = UDim2.fromOffset(32, 30),
    BackgroundColor3 = COLORS.Panel2,
    Text = "—",
    TextColor3 = COLORS.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 18,
    AutoButtonColor = false,
}, Top)
corner(Minimize, 8)

local Close = create("TextButton", {
    Position = UDim2.new(1, -42, 0, 8),
    Size = UDim2.fromOffset(32, 30),
    BackgroundColor3 = Color3.fromRGB(70, 28, 48),
    Text = "×",
    TextColor3 = COLORS.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 20,
    AutoButtonColor = false,
}, Top)
corner(Close, 8)

local Sidebar = create("Frame", {
    Position = UDim2.fromOffset(12, 60),
    Size = UDim2.new(0, 142, 1, -72),
    BackgroundColor3 = COLORS.Panel,
    BorderSizePixel = 0,
}, Main)
corner(Sidebar, 10)

local Content = create("Frame", {
    Position = UDim2.fromOffset(164, 60),
    Size = UDim2.new(1, -176, 1, -72),
    BackgroundColor3 = COLORS.Panel,
    BorderSizePixel = 0,
}, Main)
corner(Content, 10)

local PageTitle = create("TextLabel", {
    Position = UDim2.fromOffset(16, 10),
    Size = UDim2.new(1, -32, 0, 28),
    BackgroundTransparency = 1,
    Text = "Overview",
    TextColor3 = COLORS.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 17,
    TextXAlignment = Enum.TextXAlignment.Left,
}, Content)

local PageBody = create("ScrollingFrame", {
    Position = UDim2.fromOffset(12, 46),
    Size = UDim2.new(1, -24, 1, -58),
    BackgroundTransparency = 1,
    BorderSizePixel = 0,
    ScrollBarThickness = 3,
    ScrollBarImageColor3 = COLORS.Accent,
    CanvasSize = UDim2.new(),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, Content)
create("UIListLayout", {
    Padding = UDim.new(0, 8),
    SortOrder = Enum.SortOrder.LayoutOrder,
}, PageBody)
create("UIPadding", {
    PaddingBottom = UDim.new(0, 8),
    PaddingRight = UDim.new(0, 5),
}, PageBody)

local ToastHolder = create("Frame", {
    AnchorPoint = Vector2.new(1, 0),
    Position = UDim2.new(1, -14, 0, 58),
    Size = UDim2.fromOffset(260, 180),
    BackgroundTransparency = 1,
}, ScreenGui)
create("UIListLayout", {
    Padding = UDim.new(0, 6),
    HorizontalAlignment = Enum.HorizontalAlignment.Right,
    SortOrder = Enum.SortOrder.LayoutOrder,
}, ToastHolder)

notify = function(message, good)
    if CleanedUp or _G.PapirosHubNotifications == false
        or _G.SealzHubNotifications == false then return end
    local ok, itemOrError = pcall(function()
        local item = create("TextLabel", {
        Size = UDim2.fromOffset(250, 38),
        BackgroundColor3 = COLORS.Panel2,
        BackgroundTransparency = 0.05,
        Text = tostring(message),
        TextColor3 = COLORS.Text,
        Font = Enum.Font.GothamMedium,
        TextSize = 12,
        TextWrapped = true,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTransparency = 1,
        }, ToastHolder)
        corner(item, 8)
        stroke(item, good and COLORS.Good or COLORS.Accent, 1, 0.2)
        create("UIPadding", {
            PaddingLeft = UDim.new(0, 10),
            PaddingRight = UDim.new(0, 8),
        }, item)
        tween(item, 0.16, {TextTransparency = 0, BackgroundTransparency = 0.05})
        task.delay(2.8, function()
            if not CleanedUp and item and item.Parent then
                tween(item, 0.2, {TextTransparency = 1, BackgroundTransparency = 1})
                task.wait(0.22)
                if not CleanedUp and item and item.Parent then
                    pcall(function() item:Destroy() end)
                end
            end
        end)
        return item
    end)
    if not ok then
        warn("Papiros Hub notification error: " .. tostring(itemOrError))
    end
end

-- Feature lifecycle manager.
-- Start callbacks must return quickly; long-running work belongs in task loops
-- that periodically check the supplied token's Cancelled flag.
local FeatureManager = {}
FeatureManager.Registry = {}
FeatureManager.Active = {}
FeatureManager.MovementOwner = nil

function FeatureManager:Register(name, config)
    assert(type(name) == "string" and name ~= "", "Feature name must be a non-empty string")
    assert(type(config) == "table", "Feature config must be a table")
    assert(config.Start == nil or type(config.Start) == "function", "Start must be a function")
    assert(config.Stop == nil or type(config.Stop) == "function", "Stop must be a function")
    if self.Active[name] then
        self:Stop(name, "Feature configuration replaced")
    end
    self.Registry[name] = config
end

function FeatureManager:IsActive(name)
    return self.Active[name] ~= nil
end

function FeatureManager:Stop(name, reason)
    local token = self.Active[name]
    if not token then return false end

    -- Mark cancelled before cleanup so any worker loop can exit immediately.
    token.Cancelled = true
    self.Active[name] = nil

    if self.MovementOwner == name then
        self.MovementOwner = nil
    end

    local cfg = self.Registry[name]
    if cfg and cfg.Stop then
        local ok, err = pcall(cfg.Stop, reason or "Stopped", token)
        if not ok then
            Protection:Record("Feature stop: " .. name, err)
            notify("Stop error (" .. name .. "): " .. tostring(err), false)
        end
    end
    return true
end

function FeatureManager:Start(name)
    local cfg = self.Registry[name]
    if not cfg then
        notify("Feature is not registered: " .. tostring(name), false)
        return false
    end
    if self.Active[name] then return true end

    -- A single movement feature may own movement at any moment.
    if cfg.Movement then
        local previous = self.MovementOwner
        if previous and previous ~= name then
            self:Stop(previous, "Movement control transferred to " .. name)
        end
    end

    local token = {Cancelled = false, Name = name}
    self.Active[name] = token
    if cfg.Movement then
        self.MovementOwner = name
    end

    local ok, result = true, nil
    if cfg.Start then
        ok, result = pcall(cfg.Start, token)
    end

    if not ok then
        Protection:Record("Feature start: " .. name, result)
    end

    if not ok or result == false or token.Cancelled then
        self:Stop(name, "Start failed")
        notify("Could not start " .. name .. ": " .. tostring(result or "start callback failed"), false)
        return false
    end

    notify(name .. " enabled", true)
    return true
end

function FeatureManager:StopAll()
    local names = {}
    for name in pairs(self.Active) do
        table.insert(names, name)
    end
    for _, name in ipairs(names) do
        self:Stop(name, "STOP ALL")
    end
    self.MovementOwner = nil
    notify("All registered features stopped", true)
end

function FeatureManager:SelfTest()
    if next(self.Active) ~= nil then
        notify("Stop active features before running the manager test", false)
        return false
    end

    -- Test against an isolated snapshot, then always restore the live manager.
    local savedRegistry, savedActive, savedOwner =
        self.Registry, self.Active, self.MovementOwner
    self.Registry, self.Active, self.MovementOwner = {}, {}, nil

    local passed = false
    local testOk, testError = pcall(function()
        local aStopped, bStopped = false, false
        self:Register("__TEST_MOVE_A", {
            Movement = true,
            Start = function(token) return not token.Cancelled end,
            Stop = function() aStopped = true end,
        })
        self:Register("__TEST_MOVE_B", {
            Movement = true,
            Start = function(token) return not token.Cancelled end,
            Stop = function() bStopped = true end,
        })

        local okA = self:Start("__TEST_MOVE_A")
        local transferred = self:Start("__TEST_MOVE_B")
        local ownerCorrect = self.MovementOwner == "__TEST_MOVE_B"
            and not self:IsActive("__TEST_MOVE_A")
            and self:IsActive("__TEST_MOVE_B")
            and aStopped

        self:StopAll()
        local stoppedAll = not self:IsActive("__TEST_MOVE_A")
            and not self:IsActive("__TEST_MOVE_B")
            and self.MovementOwner == nil
            and bStopped
        passed = okA and transferred and ownerCorrect and stoppedAll
    end)

    -- Best-effort stop of any temporary test worker before restoring references.
    if next(self.Active) ~= nil then
        pcall(function() self:StopAll() end)
    end
    self.Registry, self.Active, self.MovementOwner =
        savedRegistry, savedActive, savedOwner

    if not testOk then
        warn("Papiros Hub manager self-test error: " .. tostring(testError))
    end
    notify(passed and "Manager self-test passed (4 checks)" or "Manager self-test failed", passed)
    return passed
end

-- Register safe lifecycle placeholders. They deliberately do not pretend
-- to perform game-specific Blox Fruits actions.
local function unavailableFeature(name, movement)
    FeatureManager:Register(name, {
        Movement = movement == true,
        Start = function()
            notify(name .. " is not connected to a supported game routine", false)
            return false
        end,
    })
end

unavailableFeature("Auto Farm", true)
unavailableFeature("Teleport", true)
unavailableFeature("Sea Teleport", true)
unavailableFeature("Combat", false)
unavailableFeature("ESP Players", false)
unavailableFeature("ESP NPCs", false)
unavailableFeature("ESP Fruits", false)

local TABS = {
    "Overview", "Protection", "Auto Farm", "Combat", "Teleport", "Sea Teleport",
    "Shop", "ESP", "Fruit", "Player Settings", "Misc", "UI Settings"
}
local TabButtons = {}

local function clearPage()
    for _, child in ipairs(PageBody:GetChildren()) do
        if child:IsA("GuiObject") then child:Destroy() end
    end
end

local function section(text)
    local label = create("TextLabel", {
        Size = UDim2.new(1, -4, 0, 28),
        BackgroundTransparency = 1,
        Text = text,
        TextColor3 = COLORS.Accent,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, PageBody)
    return label
end

local function infoCard(title, description)
    local card = create("Frame", {
        Size = UDim2.new(1, -4, 0, 68),
        BackgroundColor3 = COLORS.Panel2,
        BorderSizePixel = 0,
    }, PageBody)
    corner(card, 8)
    create("TextLabel", {
        Position = UDim2.fromOffset(10, 7),
        Size = UDim2.new(1, -20, 0, 20),
        BackgroundTransparency = 1,
        Text = title,
        TextColor3 = COLORS.Text,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, card)
    create("TextLabel", {
        Position = UDim2.fromOffset(10, 29),
        Size = UDim2.new(1, -20, 0, 32),
        BackgroundTransparency = 1,
        Text = description,
        TextColor3 = COLORS.Muted,
        Font = Enum.Font.Gotham,
        TextSize = 10,
        TextWrapped = true,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
    }, card)
end

local function actionButton(label, callback, color)
    local button = create("TextButton", {
        Size = UDim2.new(1, -4, 0, 36),
        BackgroundColor3 = color or COLORS.Accent2,
        Text = label,
        TextColor3 = COLORS.Text,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        AutoButtonColor = false,
    }, PageBody)
    corner(button, 8)
    bind(button.Activated, callback)
    bind(button.MouseEnter, function()
        tween(button, 0.12, {BackgroundColor3 = COLORS.Accent})
    end)
    bind(button.MouseLeave, function()
        tween(button, 0.12, {BackgroundColor3 = color or COLORS.Accent2})
    end)
    return button
end

local function toggleRow(label, initial, callback)
    local enabled = initial == true
    local row = create("Frame", {
        Size = UDim2.new(1, -4, 0, 38),
        BackgroundColor3 = COLORS.Panel2,
        BorderSizePixel = 0,
    }, PageBody)
    corner(row, 8)
    create("TextLabel", {
        Position = UDim2.fromOffset(10, 0),
        Size = UDim2.new(1, -76, 1, 0),
        BackgroundTransparency = 1,
        Text = label,
        TextColor3 = COLORS.Text,
        Font = Enum.Font.GothamMedium,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, row)
    local switch = create("TextButton", {
        Position = UDim2.new(1, -58, 0.5, -12),
        Size = UDim2.fromOffset(48, 24),
        BackgroundColor3 = enabled and COLORS.Good or Color3.fromRGB(75, 65, 88),
        Text = enabled and "ON" or "OFF",
        TextColor3 = COLORS.Text,
        Font = Enum.Font.GothamBold,
        TextSize = 10,
        AutoButtonColor = false,
    }, row)
    corner(switch, 12)
    bind(switch.Activated, function()
        enabled = not enabled
        switch.Text = enabled and "ON" or "OFF"
        tween(switch, 0.12, {
            BackgroundColor3 = enabled and COLORS.Good or Color3.fromRGB(75, 65, 88)
        })
        if callback then callback(enabled) end
    end)
end

local function renderTab(tab)
    PageTitle.Text = tab
    clearPage()

    if tab == "Overview" then
        section("PAPIROS HUB")
        infoCard("Single-file foundation", "Mobile-friendly interface, local state, notifications and feature lifecycle controls.")
        infoCard("Runtime status", "UI loaded. Game-specific automation is not connected in this build.")
        actionButton("STOP ALL", function() FeatureManager:StopAll() end, Color3.fromRGB(120, 35, 60))
        actionButton("Show status", function()
            local count = 0
            for _ in pairs(FeatureManager.Active) do count += 1 end
            notify("Active registered features: " .. count, true)
        end)
        actionButton("Run manager self-test", function()
            FeatureManager:SelfTest()
        end)
    elseif tab == "Protection" then
        section("PAPIROS PROTECTION")
        infoCard("Status", Protection:GetSummary())
        infoCard("Purpose", "Catches repeated UI callback errors, records diagnostics and disconnects a listener after 3 consecutive failures.")
        infoCard("Limitations", "This is stability protection only. It cannot prevent game kicks, bans or anti-cheat detection.")
        actionButton("View latest error", function()
            local entry = Protection.LastError
            if entry then
                notify(entry.Source .. ": " .. entry.Message, false)
            else
                notify("No errors recorded", true)
            end
        end)
        actionButton("Clear error log", function()
            Protection.Log = {}
            Protection.ErrorCount = 0
            Protection.LastError = nil
            notify("Protection log cleared", true)
            renderTab("Protection")
        end)
        actionButton("STOP ALL FEATURES", function()
            FeatureManager:StopAll()
        end, Color3.fromRGB(120, 35, 60))
    elseif tab == "Auto Farm" then
        section("AUTO FARM")
        infoCard("Status", "The interface is ready, but quest selection, enemy targeting and farming routines are not implemented here.")
        actionButton("Start Auto Farm", function() FeatureManager:Start("Auto Farm") end)
        actionButton("Stop Auto Farm", function() FeatureManager:Stop("Auto Farm", "User stop") end, Color3.fromRGB(120, 35, 60))
    elseif tab == "Combat" then
        section("COMBAT")
        infoCard("Status", "Combat controls are placeholders until a supported, game-authorized routine is connected.")
        actionButton("Enable Combat", function() FeatureManager:Start("Combat") end)
        actionButton("Stop Combat", function() FeatureManager:Stop("Combat", "User stop") end, Color3.fromRGB(120, 35, 60))
        toggleRow("Auto Haki — UI setting only", false, function(v)
            notify("Auto Haki preference: " .. tostring(v), true)
        end)
    elseif tab == "Teleport" then
        section("TELEPORT")
        infoCard("Status", "Island destinations and movement routines are not connected in this build.")
        actionButton("Start Teleport", function() FeatureManager:Start("Teleport") end)
        actionButton("Stop Teleport", function() FeatureManager:Stop("Teleport", "User stop") end, Color3.fromRGB(120, 35, 60))
    elseif tab == "Sea Teleport" then
        section("SEA TELEPORT")
        infoCard("Status", "Sequential NPC transitions between seas are not implemented in this build.")
        actionButton("Start Sea Teleport", function() FeatureManager:Start("Sea Teleport") end)
        actionButton("Stop Sea Teleport", function() FeatureManager:Stop("Sea Teleport", "User stop") end, Color3.fromRGB(120, 35, 60))
    elseif tab == "Shop" then
        section("SHOP CATALOG")
        infoCard("Catalog unavailable", "No item, price, seller or requirement data is included until it can be verified.")
    elseif tab == "ESP" then
        section("ESP")
        infoCard("Status", "Player, NPC and fruit ESP routines are not connected in this build.")
        actionButton("ESP Players", function() FeatureManager:Start("ESP Players") end)
        actionButton("ESP NPCs", function() FeatureManager:Start("ESP NPCs") end)
        actionButton("ESP Fruits", function() FeatureManager:Start("ESP Fruits") end)
        actionButton("Stop all ESP", function()
            FeatureManager:Stop("ESP Players", "User stop")
            FeatureManager:Stop("ESP NPCs", "User stop")
            FeatureManager:Stop("ESP Fruits", "User stop")
        end, Color3.fromRGB(120, 35, 60))
    elseif tab == "Fruit" then
        section("FRUIT")
        infoCard("Notifications", "Fruit notification preference can be toggled locally. No world scanning is active.")
        toggleRow("Fruit notifications — local preference", true, function(v)
            notify("Fruit notifications preference: " .. tostring(v), true)
        end)
    elseif tab == "Player Settings" then
        section("PLAYER SETTINGS")
        infoCard("Settings", "This build does not change movement speed, jump power or other character properties.")
        toggleRow("Show UI notifications", true, function(v)
            _G.PapirosHubNotifications = v
        end)
    elseif tab == "Misc" then
        section("MISC")
        toggleRow("Reduce UI animations", false, function(v)
            _G.PapirosHubReducedAnimations = v
            notify("Reduced animations: " .. tostring(v), true)
        end)
        actionButton("STOP ALL FEATURES", function() FeatureManager:StopAll() end, Color3.fromRGB(120, 35, 60))
    elseif tab == "UI Settings" then
        section("INTERFACE")
        toggleRow("Compact interface", false, function(v)
            Main.Size = v and UDim2.fromOffset(540, 360) or UDim2.fromOffset(620, 410)
            notify("Compact interface: " .. tostring(v), true)
        end)
        actionButton("Reset window position", function()
            Main.Position = UDim2.new(0.5, -310, 0.5, -205)
            notify("Window position reset", true)
        end)
    end
end

for index, tab in ipairs(TABS) do
    local button = create("TextButton", {
        Position = UDim2.fromOffset(8, 6 + (index - 1) * 27),
        Size = UDim2.new(1, -16, 0, 24),
        BackgroundColor3 = tab == "Overview" and COLORS.Accent2 or COLORS.Panel,
        Text = tab,
        TextColor3 = COLORS.Text,
        Font = Enum.Font.GothamMedium,
        TextSize = 10,
        AutoButtonColor = false,
    }, Sidebar)
    corner(button, 7)
    TabButtons[tab] = button
    bind(button.Activated, function()
        for _, other in pairs(TabButtons) do
            tween(other, 0.1, {BackgroundColor3 = COLORS.Panel})
        end
        tween(button, 0.1, {BackgroundColor3 = COLORS.Accent2})
        renderTab(tab)
    end)
end

-- Drag support for mouse and touch. The temporary input connection is
-- disconnected immediately when the gesture ends, so repeated drags do not
-- grow the global connection list.
local dragging = false
local dragStart, startPosition
local dragConnection = nil

local function disconnectDragConnection()
    local connection = dragConnection
    dragConnection = nil
    if not connection then return end

    pcall(function()
        if connection.Connected then connection:Disconnect() end
    end)

    for index = #Connections, 1, -1 do
        if Connections[index] == connection then
            table.remove(Connections, index)
            break
        end
    end
end

bind(Top.InputBegan, function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        disconnectDragConnection()
        dragging = true
        dragStart = input.Position
        startPosition = Main.Position

        dragConnection = bind(input.Changed, function()
            local state = input.UserInputState
            if state == Enum.UserInputState.End or state == Enum.UserInputState.Cancel then
                dragging = false
                disconnectDragConnection()
            end
        end)

        if not dragConnection then
            dragging = false
        end
    end
end)

bind(UserInputService.InputChanged, function(input)
    if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
        or input.UserInputType == Enum.UserInputType.Touch) then
        local delta = input.Position - dragStart
        Main.Position = UDim2.new(
            startPosition.X.Scale, startPosition.X.Offset + delta.X,
            startPosition.Y.Scale, startPosition.Y.Offset + delta.Y
        )
    end
end)

local minimized = false
bind(Minimize.Activated, function()
    minimized = not minimized
    Sidebar.Visible = not minimized
    Content.Visible = not minimized
    Main.Size = minimized and UDim2.fromOffset(620, 48) or UDim2.fromOffset(620, 410)
    Minimize.Text = minimized and "+" or "—"
end)

local function cleanup(reason)
    if CleanedUp then return end
    CleanedUp = true

    -- Stop feature workers and temporary drag handling before bulk disconnect.
    pcall(function()
        FeatureManager:StopAll()
    end)
    dragging = false
    disconnectDragConnection()

    local connectionsToClose = Connections
    Connections = {}
    for _, connection in ipairs(connectionsToClose) do
        pcall(function()
            if connection and connection.Connected then
                connection:Disconnect()
            end
        end)
    end
    if cameraConnection then
        pcall(function() cameraConnection:Disconnect() end)
        cameraConnection = nil
    end

    if ScreenGui and ScreenGui.Parent then
        pcall(function() ScreenGui:Destroy() end)
    end
    RootGui = nil

    if type(_G.PapirosHub) == "table" and _G.PapirosHub.Version == VERSION then
        _G.PapirosHub = nil
    end
    if type(_G.SealzHub) == "table" then
        _G.SealzHub = nil
    end
end

bind(Close.Activated, function()
    cleanup("Closed by user")
end)

renderTab("Overview")
notify("Papiros Hub v" .. VERSION .. " loaded", true)

-- Expose a small local API for debugging and clean re-execution.
_G.PapirosHub = {
    Version = VERSION,
    Notify = notify,
    Features = FeatureManager,
    Protection = Protection,
    StopAll = function()
        if not CleanedUp then FeatureManager:StopAll() end
    end,
    Cleanup = cleanup,
}
