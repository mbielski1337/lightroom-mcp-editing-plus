local LrDate = import "LrDate"
local LrFunctionContext = import "LrFunctionContext"
local LrSocket = import "LrSocket"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local Settings = require "Settings"
local Token = require "Token"

local Server = {}

local state = {
    running = false,
    starting = false,
    stopRequested = false,
    stopReason = nil,
    token = nil,
    instance = nil,
    startedAt = nil,
    requestPort = nil,
    responsePort = nil,
    recvSocket = nil,
    sendSocket = nil,
    recvGen = 0,
    sendGen = 0,
    recvListening = false,
    sendListening = false,
    recvConnected = false,
    sendConnected = false,
    recvNeedsReconnect = false,
    sendNeedsRebind = false,
    lastRecvReconnect = 0,
    lastSendRebind = 0,
    queue = {},
    droppedTooLong = 0,
    droppedQueueFull = 0,
    loggedTooLong = 0,
    loggedQueueFull = 0,
    lastError = nil,
    lastSocketError = nil,
    lastSocketErrorLogged = 0,
    clientLogged = false,
    restartPending = false,
}

local handlerTable = nil

local function now()
    return LrDate.currentTime()
end

local function buildHandlers()
    if handlerTable then
        return handlerTable
    end
    local CmdRead = require "CmdRead"
    local CmdWrite = require "CmdWrite"
    local CmdPreset = require "CmdPreset"
    local CmdEnhance = require "CmdEnhance"
    local CmdDevelopTools = require "CmdDevelopTools"
    local CmdLibrary = require "CmdLibrary"
    local CmdPreview = require "CmdPreview"
    local CmdView = require "CmdView"
    local CmdMasks = require "CmdMasks"
    handlerTable = {
        ping = CmdRead.ping,
        status = CmdRead.status,
        get_selection = CmdRead.getSelection,
        find_photos = CmdRead.findPhotos,
        list_collections = CmdRead.listCollections,
        get_develop_settings = CmdRead.getDevelopSettings,
        list_presets = CmdRead.listPresets,
        list_snapshots = CmdRead.listSnapshots,
        get_ai_status = CmdRead.getAiStatus,
        render_preview = CmdPreview.renderPreview,
        show_in_develop = CmdView.showInDevelop,
        set_develop_settings = CmdWrite.setDevelopSettings,
        create_snapshot = CmdWrite.createSnapshot,
        restore_snapshot = CmdWrite.restoreSnapshot,
        apply_preset = CmdPreset.applyPreset,
        copy_settings = CmdPreset.copySettings,
        auto_tone = CmdDevelopTools.autoTone,
        auto_white_balance = CmdDevelopTools.autoWhiteBalance,
        set_point_color = CmdDevelopTools.setPointColor,
        set_reflection_removal = CmdDevelopTools.setReflectionRemoval,
        set_lens_blur = CmdDevelopTools.setLensBlur,
        update_process_version = CmdDevelopTools.updateProcessVersion,
        apply_denoise = CmdEnhance.applyDenoise,
        set_enhance = CmdEnhance.setEnhance,
        set_crop_aspect = CmdLibrary.setCropAspect,
        rotate = CmdLibrary.rotate,
        build_smart_previews = CmdLibrary.buildSmartPreviews,
        create_mask = CmdMasks.createMask,
        add_gradient_mask = CmdMasks.addGradientMask,
    }
    return handlerTable
end

local function validId(id)
    return type(id) == "string" and #id >= 1 and #id <= 64 and string.find(id, "^[A-Za-z0-9_%-]+$") ~= nil
end

local function bindReceive(context)
    state.recvGen = state.recvGen + 1
    local g = state.recvGen
    state.recvListening = false
    state.recvConnected = false
    state.recvSocket = LrSocket.bind {
        functionContext = context,
        plugin = _PLUGIN,
        port = state.requestPort,
        mode = "receive",
        address = "localhost",
        onConnecting = function(socket, port)
            if g ~= state.recvGen then return end
            state.recvListening = true
        end,
        onConnected = function(socket, port)
            if g ~= state.recvGen then return end
            state.recvConnected = true
        end,
        onMessage = function(socket, message)
            if g ~= state.recvGen then return end
            if type(message) ~= "string" then return end
            if #message > Constants.MAX_INBOUND_LINE then
                state.droppedTooLong = state.droppedTooLong + 1
                return
            end
            if #state.queue >= Constants.MAX_QUEUE then
                state.droppedQueueFull = state.droppedQueueFull + 1
                return
            end
            state.queue[#state.queue + 1] = message
        end,
        onClosed = function(socket)
            if g ~= state.recvGen then return end
            state.recvConnected = false
            state.recvNeedsReconnect = true
            state.sendNeedsRebind = true
        end,
        onError = function(socket, err)
            if g ~= state.recvGen then return end
            if err == "timeout" then
                if not state.recvConnected then
                    state.recvNeedsReconnect = true
                end
            else
                state.lastSocketError = tostring(err)
            end
        end,
    }
end

local function bindSend(context)
    state.sendGen = state.sendGen + 1
    local g = state.sendGen
    state.sendListening = false
    state.sendConnected = false
    state.sendSocket = LrSocket.bind {
        functionContext = context,
        plugin = _PLUGIN,
        port = state.responsePort,
        mode = "send",
        address = "localhost",
        onConnecting = function(socket, port)
            if g ~= state.sendGen then return end
            state.sendListening = true
        end,
        onConnected = function(socket, port)
            if g ~= state.sendGen then return end
            state.sendConnected = true
            state.sendNeedsRebind = false
        end,
        onMessage = function(socket, message)
        end,
        onClosed = function(socket)
            if g ~= state.sendGen then return end
            state.sendConnected = false
            state.sendNeedsRebind = true
        end,
        onError = function(socket, err)
            if g ~= state.sendGen then return end
            if not state.sendConnected then
                state.sendNeedsRebind = true
            end
            if err ~= "timeout" then
                state.lastSocketError = tostring(err)
            end
        end,
    }
end

local function closeSockets()
    state.recvGen = state.recvGen + 1
    state.sendGen = state.sendGen + 1
    local r, s = state.recvSocket, state.sendSocket
    state.recvSocket = nil
    state.sendSocket = nil
    if r then
        LrTasks.pcall(function() r:close() end)
    end
    if s then
        LrTasks.pcall(function() s:close() end)
    end
    state.recvListening = false
    state.sendListening = false
    state.recvConnected = false
    state.sendConnected = false
end

local function bindBoth(context)
    local lastLog = 0
    for attempt = 1, 60 do
        if state.stopRequested then
            return false
        end
        local okR = LrTasks.pcall(bindReceive, context)
        local okS = okR and LrTasks.pcall(bindSend, context)
        if okR and okS then
            local waited = 0
            while waited < 1.0 and not (state.recvListening and state.sendListening) do
                LrTasks.sleep(0.05)
                waited = waited + 0.05
            end
            if state.recvListening and state.sendListening then
                return true
            end
        end
        closeSockets()
        if now() - lastLog >= 10 then
            Log.warn("bind failed attempt=" .. attempt)
            lastLog = now()
        end
        LrTasks.sleep(1.0)
    end
    return false
end

local function maintenance(context)
    if state.droppedTooLong ~= state.loggedTooLong or state.droppedQueueFull ~= state.loggedQueueFull then
        state.loggedTooLong = state.droppedTooLong
        state.loggedQueueFull = state.droppedQueueFull
        Log.warn("dropped messages too_long=" .. state.droppedTooLong .. " queue_full=" .. state.droppedQueueFull)
    end
    local connected = state.recvConnected and state.sendConnected
    if connected and not state.clientLogged then
        state.clientLogged = true
        Log.info("client connected")
    elseif not state.recvConnected and state.clientLogged then
        state.clientLogged = false
        Log.info("client disconnected")
    end
    local t = now()
    if state.recvNeedsReconnect and t - state.lastRecvReconnect >= 0.5 then
        state.recvNeedsReconnect = false
        state.lastRecvReconnect = t
        local sock = state.recvSocket
        if sock then
            LrTasks.pcall(function() sock:reconnect() end)
        end
    end
    if state.sendNeedsRebind and t - state.lastSendRebind >= 1.0 then
        state.sendNeedsRebind = false
        state.lastSendRebind = t
        state.sendGen = state.sendGen + 1
        local old = state.sendSocket
        state.sendSocket = nil
        state.sendConnected = false
        if old then
            LrTasks.pcall(function() old:close() end)
        end
        LrTasks.sleep(0.1)
        local ok, err = LrTasks.pcall(bindSend, context)
        if not ok then
            state.sendNeedsRebind = true
            state.lastSocketError = "send rebind failed: " .. tostring(err)
        end
    end
    if state.lastSocketError and t - state.lastSocketErrorLogged >= 30 then
        Log.warn("socket error " .. tostring(state.lastSocketError))
        state.lastSocketErrorLogged = t
        state.lastSocketError = nil
    end
end

local function send(line)
    local sock = state.sendSocket
    if not sock then
        return false
    end
    local ok = LrTasks.pcall(function() sock:send(line .. "\n") end)
    return ok
end

local function respondOk(id, result)
    local ok, line = pcall(Json.encode, { v = 1, id = id or Json.null, ok = true, result = result })
    if not ok then
        line = Json.encode({ v = 1, id = id or Json.null, ok = false,
            error = { code = "internal", message = "could not encode result" } })
    end
    return send(line)
end

local function respondError(id, code, message, details)
    local err = { code = code, message = Errors.oneLine(message) }
    if type(details) == "table" then
        err.details = details
    end
    local ok, line = pcall(Json.encode, { v = 1, id = id or Json.null, ok = false, error = err })
    if not ok then
        line = Json.encode({ v = 1, id = id or Json.null, ok = false,
            error = { code = "internal", message = "could not encode error" } })
    end
    return send(line)
end

local function waitForSend()
    local waited = 0
    while not state.sendConnected and waited < 5 do
        LrTasks.sleep(0.05)
        waited = waited + 0.05
    end
    return state.sendConnected
end

local function handleHello(id, params)
    if state.stopRequested then
        respondError(id, "shutting_down", "The plug-in is stopping")
        return
    end
    local nonce = type(params) == "table" and params.nonce or nil
    if not Token.validNonce(nonce) then
        respondError(id, "invalid_params", "nonce must be 32 to 64 lowercase hex characters")
        return
    end
    local proof = Token.proof(state.token, nonce)
    if not proof then
        respondError(id, "capability_missing", "LrDigest.HMAC is not available, so the plug-in cannot prove itself",
            { functions = { "LrDigest.HMAC" } })
        Log.warn("hello failed id=" .. id .. " (no HMAC)")
        return
    end
    if not waitForSend() then
        Log.warn("dropped id=" .. id .. " cmd=hello (no response connection)")
        return
    end
    respondOk(id, { proof = proof, protocol = Constants.PROTOCOL, instance = state.instance or Json.null })
    Log.debug("cmd=hello id=" .. id .. " result=ok")
end

local function processLine(line)
    local okDecode, req = pcall(Json.decode, line)
    if not okDecode or type(req) ~= "table" or req == Json.null or Json.isArray(req) then
        respondError(nil, "bad_request", "Request is not a valid JSON object")
        Log.warn("bad request (not a JSON object)")
        return
    end
    local id = validId(req.id) and req.id or nil
    if req.v ~= 1 then
        respondError(id, "bad_request", "Unsupported protocol version")
        return
    end
    if not id then
        respondError(nil, "bad_request", "Missing or invalid request id")
        return
    end
    if req.cmd == "hello" then
        handleHello(id, req.params)
        return
    end
    if not Token.matches(req.token, state.token) then
        respondError(id, "unauthorized", "Token missing or wrong")
        Log.warn("auth failed id=" .. id)
        return
    end
    local cmd = req.cmd
    local handlers = buildHandlers()
    local handler = type(cmd) == "string" and handlers[cmd] or nil
    if not handler then
        respondError(id, "unknown_command", "Unknown command")
        Log.warn("unknown command id=" .. id)
        return
    end
    local params = req.params
    if params == nil or params == Json.null then
        params = {}
    end
    if type(params) ~= "table" or Json.isArray(params) then
        respondError(id, "invalid_params", "params must be an object")
        return
    end
    if state.stopRequested then
        respondError(id, "shutting_down", "The plug-in is stopping")
        return
    end
    if not waitForSend() then
        Log.warn("dropped id=" .. id .. " cmd=" .. cmd .. " (no response connection)")
        return
    end
    local started = now()
    local budget = Constants.BUDGETS[cmd]
    local margin = Constants.HARD_MARGIN[cmd]
    local ctx = {
        id = id,
        cmd = cmd,
        startedAt = started,
        deadline = budget and (started + budget) or nil,
        hardDeadline = (budget and margin) and (started + budget + margin) or nil,
        shouldStop = function() return state.stopRequested end,
        logInfo = nil,
    }
    function ctx.timeLeft()
        if not ctx.deadline then
            return math.huge
        end
        return ctx.deadline - now()
    end
    function ctx.hardLeft()
        if not ctx.hardDeadline then
            return math.huge
        end
        return ctx.hardDeadline - now()
    end
    local Photos = require "Photos"
    Photos.beginCommand()
    local ok, result = LrTasks.pcall(handler, params, ctx)
    local ms = math.floor((now() - started) * 1000 + 0.5)
    local outcome
    if ok then
        if type(result) ~= "table" then
            result = {}
        end
        respondOk(id, result)
        outcome = "ok"
    else
        local code, message, details = Errors.parse(result)
        respondError(id, code, message, details)
        outcome = code
    end
    local line = "cmd=" .. cmd .. " id=" .. id
    if ctx.logInfo then
        line = line .. " " .. ctx.logInfo
    end
    line = line .. " ms=" .. ms .. " result=" .. outcome
    if cmd == "ping" then
        Log.debug(line)
    else
        Log.info(line)
    end
end

local function processOne()
    local message = table.remove(state.queue, 1)
    if not message then
        return
    end
    for line in string.gmatch(message, "[^\r\n]+") do
        if string.find(line, "%S") then
            processLine(line)
        end
    end
end

local function supersedeCheck()
    local ok, current = pcall(Token.readCurrent)
    if ok and type(current) == "string" and current ~= "" and current ~= state.token then
        Log.info("superseded by a newer instance")
        state.stopReason = "superseded"
        state.stopRequested = true
    end
end

local function runServer(context)
    state.stopRequested = false
    state.stopReason = nil
    state.queue = {}
    state.lastError = nil
    local okSetup, tokenOrErr = LrTasks.pcall(Token.setup)
    if not okSetup then
        state.lastError = "token setup failed: " .. Errors.oneLine(tokenOrErr)
        Log.error(state.lastError)
        return
    end
    state.token = tokenOrErr
    local okInst, inst = pcall(Token.randomHex, 4)
    state.instance = okInst and inst or "00000000"
    state.requestPort = Settings.requestPort()
    state.responsePort = Settings.responsePort()
    LrTasks.sleep(0.5)
    if not bindBoth(context) then
        if not state.stopRequested then
            state.lastError = "could not open ports " .. state.requestPort .. "/" .. state.responsePort
            Log.error(state.lastError)
        end
        closeSockets()
        return
    end
    Log.info("listening request_port=" .. state.requestPort .. " response_port=" .. state.responsePort
        .. " instance=" .. state.instance)
    state.startedAt = now()
    state.running = true
    state.starting = false
    local lastSupersede = now()
    while not state.stopRequested do
        maintenance(context)
        if now() - lastSupersede >= 1.0 then
            lastSupersede = now()
            supersedeCheck()
        end
        local okProc, errProc = LrTasks.pcall(processOne)
        if not okProc then
            Log.error("request loop error: " .. Errors.oneLine(errProc))
        end
        if #state.queue > 0 then
            LrTasks.sleep(0.05)
        else
            LrTasks.sleep(0.1)
        end
    end
end

function Server.start()
    if state.running or state.starting then
        return
    end
    state.starting = true
    LrFunctionContext.postAsyncTaskWithContext("LrMepServer", function(context)
        local ok, err = LrTasks.pcall(runServer, context)
        if not ok then
            state.lastError = "server error: " .. Errors.oneLine(err)
            Log.error(state.lastError)
        end
        closeSockets()
        local wasRunning = state.running
        state.running = false
        state.starting = false
        state.clientLogged = false
        if wasRunning then
            Log.info("stopped reason=" .. tostring(state.stopReason or "error"))
        end
        if state.restartPending then
            state.restartPending = false
            state.stopReason = nil
            state.stopRequested = false
            Log.info("pending restart starts now")
            Server.start()
        end
    end)
end

function Server.stop(reason)
    if reason ~= "restart" then
        state.restartPending = false
    end
    state.stopReason = state.stopReason or reason or "shutdown"
    state.stopRequested = true
end

function Server.isRunning()
    return state.running or state.starting
end

function Server.restart()
    Server.stop("restart")
    local waited = 0
    while (state.running or state.starting) and waited < 5 do
        LrTasks.sleep(0.1)
        waited = waited + 0.1
    end
    if state.running or state.starting then
        state.restartPending = true
        Log.warn("restart pending: the old server loop has not stopped yet")
        return false
    end
    state.stopReason = nil
    state.stopRequested = false
    Server.start()
    return true
end

function Server.clientConnected()
    return state.running and state.recvConnected and state.sendConnected
end

function Server.statusText()
    if state.running then
        local client = Server.clientConnected() and "client connected" or "no client connected"
        return "Running on ports " .. tostring(state.requestPort) .. "/" .. tostring(state.responsePort) .. ", " .. client
    end
    if state.restartPending then
        return "Restart pending: waiting for the old server loop to stop"
    end
    if state.starting then
        return "Starting"
    end
    return "Stopped: " .. tostring(state.lastError or "not started")
end

function Server.info()
    local uptime = 0
    if state.startedAt then
        uptime = math.floor(now() - state.startedAt)
    end
    return {
        instance = state.instance,
        uptime_s = uptime,
        request_port = state.requestPort or Settings.requestPort(),
        response_port = state.responsePort or Settings.responsePort(),
        running = state.running,
        client_connected = Server.clientConnected(),
    }
end

return Server
