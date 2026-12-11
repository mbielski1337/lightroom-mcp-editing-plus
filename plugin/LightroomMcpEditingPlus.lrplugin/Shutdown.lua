local LrTasks = import "LrTasks"

local Server = require "Server"

return {
    LrShutdownFunction = function(doneFunction, progressFunction)
        LrTasks.startAsyncTask(function()
            pcall(Server.stop, "shutdown")
            local waited = 0
            while Server.isRunning() and waited < 8 do
                LrTasks.sleep(0.1)
                waited = waited + 0.1
                pcall(progressFunction, math.min(waited / 8, 0.99))
            end
            pcall(progressFunction, 1)
            doneFunction()
        end)
    end,
}
