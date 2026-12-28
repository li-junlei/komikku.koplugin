local B = {}

-- Silent jobs use a result file: no invisible input trap and no blocking pipe read.
function B.run(task, root, private)
    local ui = require("ui/uimanager")
    local ffiutil = require("ffi/util")
    local F = require("km_files")
    local buffer = require("string.buffer")
    local co = assert(coroutine.running(), "后台任务必须从协程启动")
    local path = private and assert(os.tmpname()) or root .. "/sync-result"
    os.remove(path)
    local pid = ffiutil.runInSubProcess(function()
        local ok, value = pcall(task)
        F.write(path, buffer.encode({ok=ok,value=ok and value or tostring(value)}))
    end, false)
    assert(pid, "无法启动后台同步")
    ui:preventStandby()
    local started, stopping = os.time(), false
    local poll
    poll = function()
        if not ffiutil.isSubProcessDone(pid) then
            if not stopping and os.time() - started > 180 then
                stopping = true; ffiutil.terminateSubProcess(pid)
            end
            ui:scheduleIn(0.25, poll); return
        end
        local bytes = F.read(path)
        os.remove(path); os.remove(path .. ".tmp")
        ui:allowStandby()
        local ok, value = pcall(buffer.decode, bytes or "")
        if stopping then ok, value = false, "后台同步超时，本地数据已保留" end
        coroutine.resume(co, ok and value or {ok=false,value=type(value)=="string" and value or "后台同步未完成"})
    end
    ui:scheduleIn(0.25, poll)
    local result = coroutine.yield()
    if not result.ok then error(result.value) end
    return result.value
end

return B
