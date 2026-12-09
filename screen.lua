-- ---------------------------------------------------------------------------
-- GomokuScreen — full-screen UI for Gomoku (five in a row), 15x15
-- ---------------------------------------------------------------------------

local _dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local function lrequire(name)
    local key = _dir .. name
    if not package.loaded[key] then
        package.loaded[key] = assert(loadfile(_dir .. name .. ".lua"))()
    end
    return package.loaded[key]
end

local FrameContainer  = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local Size            = require("ui/size")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local _               = require("i18n")
local T               = require("ffi/util").template

local MenuHelper  = require("menu_helper")
local ScreenBase  = require("screen_base")

local GomokuBoard       = lrequire("board")
local GomokuBoardWidget = lrequire("board_widget")

-- Difficulty → search depth and time budget: GomokuBoard.AI_LEVELS (board.lua).

local GAME_RULES_EN = _([[
Gomoku — Rules

Two players alternate placing stones on the 15×15 board.
Black plays first.

The goal is to place 5 of your stones in an unbroken row
— horizontally, vertically, or diagonally.

The first player to achieve this wins.
]])

local GAME_RULES_FR = [[
Gomoku — Règles

Les deux joueurs placent alternativement des pierres sur le plateau 15×15.
Les Noirs jouent en premier.

Le but est de placer 5 pierres de sa couleur alignées sans interruption
— horizontalement, verticalement ou en diagonale.

Le premier joueur à y parvenir gagne.
]]

local GomokuScreen = ScreenBase:extend{}

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function GomokuScreen:init()
    local state = self.plugin:loadState()
    self.board  = GomokuBoard:new()
    if not self.board:load(state) then
        self.board:reset()
    end
    ScreenBase.init(self)
    if self:_isAITurn() then
        self:schedule(0.1, function() self:triggerAI() end)
    end
end

-- Five in a row or a full board ends the game.
function GomokuScreen:isRoundOver()
    return self.board.status ~= "playing"
end

function GomokuScreen:serializeState()
    return self.board:serialize()
end

-- ---------------------------------------------------------------------------
-- Layout
-- ---------------------------------------------------------------------------

function GomokuScreen:buildLayout()
    local is_landscape = self:isLandscape()

    local title_bar = self:buildTitleBar(_("Gomoku"), function()
        local items = {
            { text = _("New game"),                 callback = function() self:onNewGame() end },
            { text = self:_getDiffButtonText(),     callback = function() self:openDifficultyMenu() end },
            { text = self:_getPlayersButtonText(),  callback = function() self:openPlayersMenu() end },
            self:makeRulesButtonConfig(GAME_RULES_EN, GAME_RULES_FR),
        }
        -- Only on the human's turn against the AI, right after "New game".
        if self:canSuggest() then
            table.insert(items, 2, { text = _("Suggest a move"), callback = function() self:onSuggest() end })
        end
        return items
    end)

    local controls_w = self:getControlsWidth()
    self.status_text:setMaxWidth(controls_w)
    local controls = VerticalGroup:new{
        align = "center",
        self.status_text,
        VerticalSpan:new{ width = Size.span.vertical_large },
        self:buildActionBar({
            { text = _("Undo"), callback = function() self:onUndo() end },
        }),
    }

    -- The widget paints its own thick outer border, so the frame only pads.
    local frame_pad = Size.padding.default
    local frame_extra = 2 * frame_pad
    local budget_w, budget_h = self:getBoardBudget(title_bar, controls)
    self.board_widget = GomokuBoardWidget:new{
        board        = self.board,
        suggestion   = self.suggestion,
        max_size     = math.min(budget_w, budget_h) - frame_extra,
        onCellAction = function(r, c) self:onCellAction(r, c) end,
    }
    local board_frame = FrameContainer:new{
        padding    = frame_pad,
        margin     = 0,
        bordersize = 0,
        self.board_widget,
    }

    if is_landscape then
        local content = HorizontalGroup:new{
            align = "center",
            board_frame,
            HorizontalSpan:new{ width = self:getGutter() },
            controls,
        }
        self:buildLandscapeLayout(title_bar, content)
    else
        self:buildPortraitLayout(title_bar, board_frame,
            VerticalGroup:new{ align = "center", controls, VerticalSpan:new{ width = self:getGutter() } })
    end
    self:updateStatus()
end

-- ---------------------------------------------------------------------------
-- AI helpers
-- ---------------------------------------------------------------------------

function GomokuScreen:_isAITurn()
    if self.board.status ~= "playing" then return false end
    local players = self.plugin:getSetting("players", 1)
    if players ~= 1 then return false end
    local player_stone = self.plugin:getSetting("player_stone", 1)
    return self.board.turn ~= player_stone
end

function GomokuScreen:_isHumanTurn()
    local players = self.plugin:getSetting("players", 1)
    if players ~= 1 then return true end
    local player_stone = self.plugin:getSetting("player_stone", 1)
    return self.board.turn == player_stone
end

-- ---------------------------------------------------------------------------
-- Cell interaction
-- ---------------------------------------------------------------------------

function GomokuScreen:onCellAction(r, c)
    local board = self.board
    if board.status ~= "playing" then return end
    if not self:_isHumanTurn() then return end

    local result = board:placeStone(r, c)
    if result == "occupied" then return end
    self:clearSuggestion()

    self.board_widget:refresh()
    self.plugin:saveState(self:serializeState())
    self:updateStatus()

    if result == "won" then
        self:onGameEnd()
    elseif result == "draw" then
        self:showMessage(_("Draw!"), 3)
    elseif self:_isAITurn() then
        self:triggerAI()
    end
end

-- ---------------------------------------------------------------------------
-- Undo
-- ---------------------------------------------------------------------------

function GomokuScreen:onUndo()
    if self.board.status ~= "playing" then return end
    local players = self.plugin:getSetting("players", 1)
    local ok = self.board:undoMove()
    if ok and players == 1 then self.board:undoMove() end
    if ok then
        self:cancelScheduled()  -- a pending AI reply was to the undone position
        self:clearSuggestion()
        self.board_widget:refresh()
        self.plugin:saveState(self:serializeState())
        self:updateStatus()
        -- Undone back to a position where the AI moves (e.g. it plays first).
        if self:_isAITurn() then self:triggerAI() end
    end
end

-- ---------------------------------------------------------------------------
-- AI
-- ---------------------------------------------------------------------------

function GomokuScreen:triggerAI()
    if self.board.status ~= "playing" then return end
    if not self:_isAITurn() then return end

    self:updateStatus(_("AI is thinking..."))
    local diff  = self.plugin:getSetting("difficulty", "medium")

    self:schedule(0.05, function()
        -- Re-checked: "2 players" or the stone may have changed in the meantime.
        if not self:_isAITurn() then return end
        local move = self.board:getAIMoveForLevel(diff)
        if not move then return end

        local result = self.board:placeStone(move.r, move.c)
        self.board_widget:refresh()
        self.plugin:saveState(self:serializeState())
        self:updateStatus()

        if result == "won" then
            self:onGameEnd()
        elseif result == "draw" then
            self:showMessage(_("Draw!"), 3)
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Suggest a move (1-player mode, on the human's turn)
--
-- The engine searches for the human's side at the Hard level (which has no
-- noise), so a suggestion never takes longer than the AI's own Hard move.
-- Deferred like the AI's move; the board widget marks the cell without
-- playing it, and the next move, undo or new game clears it.
-- ---------------------------------------------------------------------------

function GomokuScreen:canSuggest()
    return self.plugin:getSetting("players", 1) == 1
        and self.board.status == "playing"
        and self:_isHumanTurn()
end

-- Drops the mark and any suggestion still being worked out.
function GomokuScreen:clearSuggestion()
    self._suggest_seq = (self._suggest_seq or 0) + 1
    self.suggestion = nil
    if self.board_widget then self.board_widget.suggestion = nil end
end

function GomokuScreen:onSuggest()
    if not self:canSuggest() then return end
    self:clearSuggestion()
    local seq = self._suggest_seq
    self:updateStatus(_("Thinking…"))
    self:schedule(0.05, function()
        if seq == self._suggest_seq then self:showSuggestion() end
    end)
end

function GomokuScreen:findSuggestion()
    local L = GomokuBoard.AI_LEVELS.hard
    local move = self.board:getAIMove(L.depth, L.budget, { width = L.width })
    return move and { r = move.r, c = move.c }
end

function GomokuScreen:showSuggestion()
    local move = self:canSuggest() and self:findSuggestion()
    if move then
        self.suggestion = move
        self.board_widget.suggestion = move
    end
    self:updateStatus()
end

-- ---------------------------------------------------------------------------
-- New game
-- ---------------------------------------------------------------------------

function GomokuScreen:onNewGame()
    self:cancelScheduled()  -- an AI move still pending belongs to the old game
    self:clearSuggestion()
    self.board = GomokuBoard:new()
    self.board:reset()
    self.plugin:saveState(self.board:serialize())
    self:buildLayout()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    if self:_isAITurn() then
        self:schedule(0.1, function() self:triggerAI() end)
    end
end

-- ---------------------------------------------------------------------------
-- Game end
-- ---------------------------------------------------------------------------

function GomokuScreen:onGameEnd()
    local winner = self.board.winner
    local msg = winner == 1 and _("Black wins!") or _("White wins!")
    self:showMessage(msg, 4)
end

-- ---------------------------------------------------------------------------
-- Status bar
-- ---------------------------------------------------------------------------

function GomokuScreen:updateStatus(msg)
    -- Any move clears the suggestion first, so this lasts until the next one.
    if not msg and self.suggestion then msg = _("Suggested move highlighted") end
    local status
    if msg then
        status = msg
    elseif self.board.status == "ended" then
        local winner = self.board.winner
        if winner == 1 then
            status = _("Black wins!")
        elseif winner == 2 then
            status = _("White wins!")
        else
            status = _("Draw!")
        end
    else
        local turn = (self.board.turn == 1) and _("Black") or _("White")
        local players = self.plugin:getSetting("players", 1)
        local dlabel
        if players == 1 then
            local diff = self.plugin:getSetting("difficulty", "medium")
            dlabel = MenuHelper.DIFFICULTY_LABELS[diff] or diff
        end
        status = self:joinStatus(
            T("%1×%1", 15),
            dlabel,
            T(_("%1 to move"), turn))
    end
    ScreenBase.updateStatus(self, status)
    -- Every move (player's or AI's) and undo ends here.
    self:refreshActionBar()
end

-- ---------------------------------------------------------------------------
-- Button helpers
-- ---------------------------------------------------------------------------

function GomokuScreen:_getPlayersButtonText()
    return T(_("Players: %1"), self.plugin:getSetting("players", 1))
end

function GomokuScreen:_getDiffButtonText()
    local diff = self.plugin:getSetting("difficulty", "medium")
    return T(_("Difficulty: %1"), MenuHelper.DIFFICULTY_LABELS[diff] or diff)
end

-- ---------------------------------------------------------------------------
-- Menus
-- ---------------------------------------------------------------------------

function GomokuScreen:openPlayersMenu()
    MenuHelper.openPickerMenu{
        title      = _("Players"),
        items      = {
            { id = 1, text = _("1 player (vs AI)") },
            { id = 2, text = _("2 players") },
        },
        current_id = self.plugin:getSetting("players", 1),
        on_select  = function(id)
            self:clearSuggestion()
            self.plugin:saveSetting("players", id)
            local btn = self.top_buttons and self.top_buttons:getButtonById("players_btn")
            if btn then btn:setText(self:_getPlayersButtonText(), btn.width) end
            self:updateStatus()
            self:onNewGame()
        end,
        parent = self,
    }
end

function GomokuScreen:openDifficultyMenu()
    MenuHelper.openDifficultyMenu{
        current   = self.plugin:getSetting("difficulty", "medium"),
        on_select = function(id)
            self.plugin:saveSetting("difficulty", id)
            local btn = self.top_buttons and self.top_buttons:getButtonById("diff_btn")
            if btn then btn:setText(self:_getDiffButtonText(), btn.width) end
            self:updateStatus()
        end,
        parent = self,
    }
end

return GomokuScreen
