-- "Suggest a move": in 1-player mode, on the human's turn, the engine's Hard
-- search marks a legal move for the human's side, without playing it. It is
-- never offered when the game is over, against a second human, or on the
-- AI's turn, and a new game or a played move drops it, even one still being
-- worked out.
local DIR = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
package.path = DIR .. "?.lua;" .. package.path

describe("Gomoku suggest a move", function()
    local saved = {}
    local Screen, Board

    -- Every other module is a stub: any field is another stub, and calling
    -- one returns its last argument, so Class:extend{} returns its table
    -- and _("x") returns "x".
    local function stub()
        return setmetatable({}, {
            __index = function(t, k) local s = stub(); rawset(t, k, s); return s end,
            __call  = function(_, a, b) if b ~= nil then return b end return a end,
        })
    end
    local function stubSearcher(name)
        return function() return stub() end, name
    end

    setup(function()
        for k, v in pairs(package.loaded) do saved[k] = v end
        for _, name in ipairs{ "screen_base", "menu_helper", "i18n", "grid_widget_base",
                                "ui/uimanager" } do
            package.loaded[name] = stub()
        end
        local searchers = package.searchers or package.loaders
        searchers[#searchers + 1] = stubSearcher
        Screen = dofile(DIR .. "screen.lua")
        Board = package.loaded[DIR .. "board"]
    end)

    teardown(function()
        local searchers = package.searchers or package.loaders
        for i = #searchers, 1, -1 do
            if searchers[i] == stubSearcher then table.remove(searchers, i) end
        end
        for k in pairs(package.loaded) do
            if saved[k] == nil then package.loaded[k] = nil end
        end
        for k, v in pairs(saved) do package.loaded[k] = v end
    end)

    -- A screen on a fresh game (methods it does not define do nothing);
    -- deferred actions queue up in `pending`
    -- until run by hand, and cancelScheduled drops them as ScreenBase does.
    local function newScreen(settings)
        settings = settings or {}
        local scr
        scr = setmetatable({
            plugin = {
                getSetting  = function(_, k, d) if settings[k] == nil then return d end return settings[k] end,
                saveSetting = function(_, k, v) settings[k] = v end,
                saveState   = function() end,
            },
            board_widget = { refresh = function() end },
            pending      = {},
            schedule     = function(self, _, fn) self.pending[#self.pending + 1] = fn end,
            cancelScheduled = function(self) self.pending = {} end,
            buildLayout  = function(self) self.board_widget = { refresh = function() end,
                                                                  suggestion = self.suggestion } end,
            status       = nil,
            updateStatus = function(self, msg)
                if not msg and self.suggestion then msg = "Suggested move highlighted" end
                self.status = msg
            end,
        }, { __index = function(_, k)
            if Screen[k] ~= nil then return Screen[k] end
            -- Plain fields the screen keeps; anything else is a method that does nothing.
            if k == "suggestion" or k == "_suggest_seq" or k == "top_buttons" then return nil end
            return function() end
        end })
        scr.board = Board:new()
        scr.board:reset()
        return scr
    end

    local function runPending(scr)
        local list = scr.pending
        scr.pending = {}
        for _, fn in ipairs(list) do fn() end
    end

    -- Hard searches until its time budget runs out: a short one here.
    before_each(function() Board.AI_TIME_SCALE = 0.02 end)
    after_each(function() Board.AI_TIME_SCALE = 1 end)

    it("marks a legal move for the human's side and does not play it", function()
        for _, stone in ipairs{ 1, 2 } do
            local scr = newScreen{ player_stone = stone }
            scr.board:placeStone(8, 8)
            if stone == 1 then scr.board:placeStone(8, 9) end
            assert.equals(stone, scr.board.turn)
            local before = scr.board:serialize()
            scr:onSuggest()
            assert.equals("Thinking…", scr.status)
            assert.is_nil(scr.suggestion)
            runPending(scr)
            local m = scr.suggestion
            assert.is_table(m)
            assert.equals(0, scr.board.grid[m.r][m.c])
            assert.same(m, scr.board_widget.suggestion)
            assert.same(before, scr.board:serialize())
            assert.equals("Suggested move highlighted", scr.status)
        end
    end)

    it("takes the human's five, and blocks the AI's", function()
        local scr = newScreen()
        -- Black (human) 8,4..8,7; White 9,4..9,7: Black to play, wins at 8,3 or 8,8.
        for c = 4, 7 do scr.board:placeStone(8, c); scr.board:placeStone(9, c) end
        scr:onSuggest()
        runPending(scr)
        local m = scr.suggestion
        assert.equals(8, m.r)
        assert.is_true(m.c == 3 or m.c == 8)

        scr = newScreen()
        -- White (AI) 9,4..9,7 with 9,3 taken by Black: Black must block 9,8.
        for _, rc in ipairs{ {1, 1}, {9, 4}, {9, 3}, {9, 5}, {1, 3}, {9, 6}, {1, 5}, {9, 7} } do
            scr.board:placeStone(rc[1], rc[2])
        end
        assert.equals(1, scr.board.turn)
        scr:onSuggest()
        runPending(scr)
        assert.same({ r = 9, c = 8 }, scr.suggestion)
    end)

    it("is not offered when the game is over, against a human, or on the AI's turn", function()
        local scr = newScreen{ players = 2 }
        assert.is_false(scr:canSuggest())
        scr:onSuggest()
        assert.equals(0, #scr.pending)

        scr = newScreen{ player_stone = 2 }  -- Black, the AI, opens
        assert.is_false(scr:canSuggest())

        scr = newScreen()
        scr.board.status = "ended"
        assert.is_false(scr:canSuggest())
        scr:onSuggest()
        assert.equals(0, #scr.pending)
    end)

    it("is dropped by a new game, even while being worked out", function()
        local scr = newScreen()
        scr:onSuggest()
        local stale = scr.pending[1]
        scr:onNewGame()
        assert.equals(0, #scr.pending)
        stale()   -- an action that ran anyway must not mark the new game
        assert.is_nil(scr.suggestion)

        scr:onSuggest()
        runPending(scr)
        assert.is_table(scr.suggestion)
        scr:onNewGame()
        assert.is_nil(scr.suggestion)
        assert.is_nil(scr.board_widget.suggestion)
    end)

    it("is dropped by undo, even while being worked out", function()
        local scr = newScreen()
        scr.board:placeStone(8, 8); scr.board:placeStone(8, 9)
        scr:onSuggest()
        local stale = scr.pending[1]
        scr:onUndo()
        assert.equals(0, #scr.pending)
        stale()
        assert.is_nil(scr.suggestion)

        scr.board:placeStone(8, 8); scr.board:placeStone(8, 9)
        scr:onSuggest()
        runPending(scr)
        assert.is_table(scr.suggestion)
        scr:onUndo()
        assert.is_nil(scr.suggestion)
        assert.is_nil(scr.board_widget.suggestion)
    end)

    it("is cleared by the move played, and kept by a tap on a stone", function()
        local scr = newScreen()
        scr.board:placeStone(8, 8); scr.board:placeStone(8, 9)
        scr:onSuggest()
        runPending(scr)
        local m = scr.suggestion
        scr:onCellAction(8, 8)          -- occupied: nothing happens
        assert.same(m, scr.suggestion)
        scr:onCellAction(m.r, m.c)
        assert.is_nil(scr.suggestion)
        assert.is_nil(scr.board_widget.suggestion)
    end)

    it("is cleared when switching to two players", function()
        local scr = newScreen()
        scr:onSuggest()
        runPending(scr)
        assert.is_table(scr.suggestion)
        local MenuHelper = package.loaded["menu_helper"]
        local picker
        MenuHelper.openPickerMenu = function(opts) picker = opts end
        scr:openPlayersMenu()
        picker.on_select(2)
        assert.is_nil(scr.suggestion)
    end)
end)
