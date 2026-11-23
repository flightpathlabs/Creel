local _, ns = ...

-- The pole on and away with one button.
--
-- With the pole away, the panel shrinks to a fishing icon where it stands.
-- A click on the icon puts on the best pole in the bags. While the pole is
-- in hand, the same button lies over the fishing icon in the panel's top
-- line, and a click puts back the weapons the pole replaced. Ending a trip
-- with the panel's button does that too, out of combat.
--
-- Equipping is the game's own /equipslot, run from a secure button, so the
-- swap back to weapons works in a fight too: the game lets weapons change
-- in combat. The button's macro is written out of combat, ahead of the
-- click.
--
-- The weapons remembered are what was in the main and off hand the last
-- time the main hand held something other than a pole. They're kept per
-- character, so a /reload or a night's sleep doesn't lose them. The ranged
-- slot is never touched.

local Pole = {}
ns.Pole = Pole

local MAIN_HAND, OFF_HAND = 16, 17

-- The icon's size on its own; over the panel it takes the size of the
-- panel's own fishing icon.
Pole.ICON_SIZE = 28

local button = CreateFrame(
    "Button",
    "CreelPoleButton",
    UIParent,
    "SecureActionButtonTemplate, SecureHandlerStateTemplate"
)
button:SetSize(Pole.ICON_SIZE, Pole.ICON_SIZE)
button:Hide()
button:SetAttribute("type", "macro")
button:RegisterForClicks("LeftButtonUp")
button:SetAttribute("useOnKeyDown", false)
button:SetMovable(true)
button:SetClampedToScreen(true)
button:RegisterForDrag("LeftButton")

-- Its look: the pole's icon with a dark edge, and the game's square
-- highlight under the mouse.
local edge = button:CreateTexture(nil, "BACKGROUND")
edge:SetColorTexture(0, 0, 0, 0.7)
edge:SetPoint("TOPLEFT", -1, 1)
edge:SetPoint("BOTTOMRIGHT", 1, -1)
local face = button:CreateTexture(nil, "ARTWORK")
face:SetAllPoints()
face:SetTexture(ns.ICON)
button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")

-- In a fight the icon for going fishing hides (it isn't needed then, and
-- addon code can't hide it once combat starts). The one for putting the
-- pole away stays while the pole is in hand, so the weapons are a click
-- away, and hides the moment they're on. The state driver watches the
-- hand itself, since nothing else can move the button in a fight.
-- creel-wanted is set out of combat by Pole.Sync.
local poleKind =
    C_Item.GetItemSubClassInfo(Enum.ItemClass.Weapon, Enum.ItemWeaponSubclass.Fishingpole)
button:SetAttribute(
    "_onstate-mode",
    [[
    if newstate == "fightAway" then
        self:Hide()
    elseif newstate ~= "fightOn" and self:GetAttribute("creel-wanted") then
        self:Show()
    end
    ]]
)
if poleKind then
    RegisterStateDriver(
        button,
        "mode",
        ("[combat,equipped:%s] fightOn; [combat] fightAway; peace"):format(poleKind)
    )
else
    RegisterStateDriver(button, "mode", "[combat] fightAway; peace")
end
Pole.button = button

-- Work for out of combat ------------------------------------------------------------

local afterCombat

local function OutOfCombat(work)
    if ns.InCombat() then
        afterCombat = work
    else
        work()
    end
end

ns.OnEvent("PLAYER_REGEN_ENABLED", function()
    local work = afterCombat
    afterCombat = nil
    if work then
        work()
    end
end)

-- Remembering the weapons -----------------------------------------------------------

local function Remembered()
    if not ns.db then
        return nil
    end
    return ns.Me().weapons
end

-- Taking the off hand off as a two-handed pole goes on, and the pole going
-- on, come as separate events. So the hands are read a moment after the
-- last of them, and only kept when the main hand isn't a pole.
local pendingRead = false

local function ReadHands()
    pendingRead = false
    if not ns.db then
        return
    end
    local main = GetInventoryItemID("player", MAIN_HAND)
    if ns.State.IsFishingPole(main) then
        return
    end
    -- Bare hands aren't worth remembering over the weapons from before.
    if not main then
        return
    end
    ns.Me().weapons = { main = main, off = GetInventoryItemID("player", OFF_HAND) }
end

-- The click that puts the pole on reads the hands first, so the weapons
-- are kept however the game orders what follows.
button:SetScript("PreClick", function()
    if not ns.State.hasPole then
        ReadHands()
    end
end)

ns.OnEvent("PLAYER_EQUIPMENT_CHANGED", function(slot)
    if (slot == MAIN_HAND or slot == OFF_HAND) and not pendingRead then
        pendingRead = true
        C_Timer.After(0.3, ReadHands)
    end
end)
ns.Listen("DATA_READY", ReadHands)

-- The pole to put on ----------------------------------------------------------------

-- The bonus a pole gives, as the Next page's data has it. Poles it doesn't
-- list count as plain ones.
local function PoleBonus(itemID)
    for _, entry in ipairs(ns.Progression and ns.Progression.worth or {}) do
        if entry.kind == "pole" and entry.itemID == itemID then
            return entry.bonus or 0
        end
    end
    return 0
end

--- The best fishing pole in the bags, if there is one.
---@return number|nil itemID
function Pole.InBags()
    local best, bestBonus
    for bag = 0, NUM_BAG_SLOTS do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local itemID = C_Container.GetContainerItemID(bag, slot)
            if itemID and ns.State.IsFishingPole(itemID) then
                local bonus = PoleBonus(itemID)
                if not best or bonus > bestBonus then
                    best, bestBonus = itemID, bonus
                end
            end
        end
    end
    return best
end

--- The weapons a click would put back, if any are remembered.
---@return table|nil  { main, off } item IDs, off may be nil
function Pole.Weapons()
    local weapons = Remembered()
    if weapons and weapons.main then
        return weapons
    end
    return nil
end

-- The macro a click runs, written for whichever way the swap goes.
local function MacroFor(role)
    if role == "away" then
        local pole = Pole.InBags()
        return pole and ("/equipslot %d item:%d"):format(MAIN_HAND, pole) or nil
    end
    local weapons = Pole.Weapons()
    if not weapons then
        return nil
    end
    local lines = { ("/equipslot %d item:%d"):format(MAIN_HAND, weapons.main) }
    if weapons.off then
        table.insert(lines, ("/equipslot %d item:%d"):format(OFF_HAND, weapons.off))
    end
    return table.concat(lines, "\n")
end

-- Placing it ------------------------------------------------------------------------

-- Where the panel says the button goes, and whether it wants one at all.
local placement

--- Puts the button where the panel wants it and sets what a click does.
--- The panel calls this whenever it shows, hides or moves.
---@param wanted boolean  whether the panel wants the button at all
---@param point string|nil  the point of UIParent its top left is placed
---                         against, the offsets from it in UIParent's
---                         units, and its size
---@param x number|nil
---@param y number|nil
---@param size number|nil
function Pole.Sync(wanted, point, x, y, size)
    placement = { wanted = wanted, point = point, x = x, y = y, size = size }
    OutOfCombat(function()
        local role = ns.State.hasPole and "on" or "away"
        local show = placement.wanted and placement.point ~= nil
        button:SetAttribute("creel-role", role)
        button:SetAttribute("macrotext", MacroFor(role))
        if show then
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", UIParent, placement.point, placement.x, placement.y)
            button:SetSize(placement.size, placement.size)
        end
        button:SetAttribute("creel-wanted", show)
        button:SetShown(show)
        -- With no pole to put on, the icon is there but faded.
        face:SetDesaturated(role == "away" and Pole.InBags() == nil)
    end)
end

-- What a click would do changes as the bags and hands do.
local function Resync()
    if placement then
        Pole.Sync(placement.wanted, placement.point, placement.x, placement.y, placement.size)
    end
end
ns.OnEvent("BAG_UPDATE_DELAYED", Resync)
ns.Listen("POLE_CHANGED", function()
    -- After the hands have been read (0.3 s on), so a pole coming off
    -- leaves the macro holding the weapons that went back on.
    C_Timer.After(0.4, Resync)
end)

-- Moving the panel by its icon --------------------------------------------------

-- Over the panel's top line the drag is the panel's own. On its own, the
-- icon moves and the panel's place follows. Moving a secure button is for
-- out of combat only, so a move under way stops as a fight begins.
local moving = false
local draggingPanel = false

local function StopMoving()
    if not moving then
        return
    end
    moving = false
    button:StopMovingOrSizing()
    button:SetUserPlaced(false)
    if ns.Panel and ns.Panel.MovedTo then
        ns.Panel.MovedTo(button:GetLeft(), button:GetTop())
    end
end

button:SetScript("OnDragStart", function(self)
    if ns.InCombat() or ns.settings.panelLocked then
        return
    end
    local panel = ns.Panel and ns.Panel.frame
    if panel and panel:IsShown() then
        draggingPanel = true
        panel:GetScript("OnDragStart")(panel)
        return
    end
    moving = true
    self:StartMoving()
end)

button:SetScript("OnDragStop", function()
    if draggingPanel then
        draggingPanel = false
        local panel = ns.Panel and ns.Panel.frame
        if panel then
            panel:GetScript("OnDragStop")(panel)
        end
        return
    end
    StopMoving()
end)

-- PLAYER_REGEN_DISABLED comes just before the lockdown, while a move can
-- still be stopped.
ns.OnEvent("PLAYER_REGEN_DISABLED", StopMoving)

-- Its tooltip -------------------------------------------------------------------

local function ItemName(itemID)
    local name = C_Item.GetItemNameByID(itemID)
    if not name then
        C_Item.RequestLoadItemDataByID(itemID)
    end
    return name or "your weapon"
end

button:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if ns.State.hasPole then
        GameTooltip:SetText("Put the pole away")
        local weapons = Pole.Weapons()
        if weapons then
            local names = ItemName(weapons.main)
            if weapons.off then
                names = names .. " and " .. ItemName(weapons.off)
            end
            GameTooltip:AddLine(("Click to put %s back on."):format(names), 1, 1, 1, true)
        else
            GameTooltip:AddLine("No weapon remembered to put back.", 1, 1, 1, true)
        end
    else
        GameTooltip:SetText("Go fishing")
        local pole = Pole.InBags()
        if pole then
            GameTooltip:AddLine(("Click to put on %s."):format(ItemName(pole)), 1, 1, 1, true)
            GameTooltip:AddLine(
                "Creel remembers your weapons and puts them back after.",
                1,
                1,
                1,
                true
            )
        else
            GameTooltip:AddLine("No fishing pole in your bags.", 1, 1, 1, true)
        end
        if not ns.settings.panelLocked then
            local muted = ns.Kit.MUTED
            GameTooltip:AddLine("Drag to move the panel.", muted[1], muted[2], muted[3], true)
        end
    end
    GameTooltip:Show()
end)
button:SetScript("OnLeave", GameTooltip_Hide)

--- Puts the remembered weapons back on, out of combat, for the End trip
--- button. In a fight the icon does it instead.
function Pole.PutAway()
    local weapons = Pole.Weapons()
    if not weapons or ns.InCombat() or not ns.State.hasPole then
        return
    end
    C_Item.EquipItemByName("item:" .. weapons.main, MAIN_HAND)
    if weapons.off then
        C_Item.EquipItemByName("item:" .. weapons.off, OFF_HAND)
    end
end
