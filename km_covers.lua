-- Only one worker may write cover .part files. Skip intermediate pages on fast swipes.
local Covers = {}
local ui = require("ui/uimanager")
local ffiutil = require("ffi/util")

function Covers.load(grid,missing,config,refresh)
    if Covers.running then
        Covers.next_job = function()
            if not grid.closed then Covers.load(grid,missing,config,refresh) end
        end
        return
    end
    local pid = ffiutil.runInSubProcess(function()
        local download = require("km_komga").downloadCover
        for _,cover in ipairs(missing) do
            pcall(download,config,cover.manga,cover.path)
        end
    end,false)
    if not pid then refresh(); return end
    Covers.running = pid
    local started,stopping = os.time(),false
    function grid.cancel_covers()
        if not stopping and Covers.running == pid then
            stopping=true
            ffiutil.terminateSubProcess(pid)
        end
    end
    local function poll()
        if not ffiutil.isSubProcessDone(pid) then
            if grid.closed or os.time()-started>90 then grid.cancel_covers() end
            ui:scheduleIn(0.25,poll)
            return
        end
        grid.cancel_covers = nil
        for _,cover in ipairs(missing) do os.remove(cover.path..".part") end
        local job = Covers.next_job
        Covers.running,Covers.next_job = nil,nil
        if job then job() end
        if not grid.closed then refresh() end
    end
    ui:scheduleIn(0.25,poll)
end
return Covers
