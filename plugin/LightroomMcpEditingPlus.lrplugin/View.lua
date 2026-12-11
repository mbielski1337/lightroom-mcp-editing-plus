local LrApplication = import "LrApplication"
local LrApplicationView = import "LrApplicationView"
local LrDevelopController = import "LrDevelopController"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrSelection = import "LrSelection"
local LrTasks = import "LrTasks"

local Log = require "Log"
local Photos = require "Photos"

local View = {}

local SELECTION_CAP = 500

local function catalog()
    return LrApplication.activeCatalog()
end

function View.currentModule()
    local ok, name = LrTasks.pcall(LrApplicationView.getCurrentModuleName)
    if ok then
        return name
    end
    return nil
end

local function targetPhoto()
    local cat = catalog()
    local ok, p = LrTasks.pcall(function() return cat:getTargetPhoto() end)
    if ok then
        return p
    end
    return nil
end

local function targetPhotos()
    local cat = catalog()
    local ok, list = LrTasks.pcall(function() return cat:getTargetPhotos() end)
    if ok and type(list) == "table" then
        return list
    end
    return {}
end

function View.capture()
    local cat = catalog()
    local okS, sources = LrTasks.pcall(function() return cat:getActiveSources() end)
    local active = targetPhoto()
    local selection = {}
    if active then
        for i, p in ipairs(targetPhotos()) do
            if i > SELECTION_CAP then
                break
            end
            selection[#selection + 1] = p
        end
    end
    return {
        module = View.currentModule(),
        sources = okS and sources or nil,
        active = active,
        selection = selection,
        sourceSwitched = false,
        moduleSwitched = false,
        selectionChanged = false,
    }
end

function View.changed(view)
    return view and (view.sourceSwitched or view.moduleSwitched or view.selectionChanged) or false
end

function View.isActive(photo)
    if not photo then
        return false
    end
    local t = targetPhoto()
    if not t then
        return false
    end
    if Photos.idOf(t) ~= Photos.idOf(photo) then
        return false
    end
    return #targetPhotos() == 1
end

local function phaseA(photo, seconds, view)
    local cat = catalog()
    local elapsed = 0
    local sinceSet = 1.0
    while elapsed < seconds do
        if sinceSet >= 1.0 then
            sinceSet = 0
            if view then
                view.selectionChanged = true
            end
            LrTasks.pcall(function() cat:setSelectedPhotos(photo, { photo }) end)
        end
        LrTasks.sleep(0.1)
        elapsed = elapsed + 0.1
        sinceSet = sinceSet + 0.1
        if View.isActive(photo) then
            return true
        end
    end
    return View.isActive(photo)
end

function View.selectOnly(photo, opts)
    opts = opts or {}
    local quick = opts.quick or 3
    local view = opts.view
    if View.isActive(photo) then
        return true
    end
    if phaseA(photo, quick, view) then
        Log.debug("select phase=A")
        return true
    end
    if not opts.allowSourceSwitch then
        return false
    end
    local cat = catalog()
    local path = Photos.raw(photo, "path")
    if type(path) == "string" then
        local parent = LrPathUtils.parent(path)
        if parent and LrFileUtils.exists(parent) == "directory" then
            local okF, folder = LrTasks.pcall(function() return cat:getFolderByPath(parent) end)
            if okF and folder then
                LrTasks.pcall(function() cat:setActiveSources({ folder }) end)
                if view then
                    view.sourceSwitched = true
                end
                LrTasks.sleep(0.5)
                if phaseA(photo, 10, view) then
                    Log.debug("select phase=B")
                    return true
                end
            end
        end
    end
    LrTasks.pcall(function() cat:setActiveSources(cat.kAllPhotos) end)
    if view then
        view.sourceSwitched = true
    end
    LrTasks.sleep(0.5)
    if phaseA(photo, 15, view) then
        Log.debug("select phase=C")
        return true
    end
    return false
end

function View.developReady()
    if View.currentModule() ~= "develop" then
        return false
    end
    local ok, v = LrTasks.pcall(LrDevelopController.getValue, "Exposure")
    return ok and type(tonumber(v)) == "number"
end

function View.openInDevelop(photo, view)
    if not View.selectOnly(photo, { allowSourceSwitch = true, view = view }) then
        return false, "selection_failed"
    end
    if View.currentModule() ~= "develop" then
        LrTasks.pcall(LrApplicationView.switchToModule, "develop")
        if view then
            view.moduleSwitched = true
        end
        Log.debug("module switch to develop")
    end
    local waited = 0
    while waited < 10 and not View.developReady() do
        LrTasks.sleep(0.2)
        waited = waited + 0.2
    end
    if not View.developReady() then
        return false, "develop_unavailable"
    end
    LrTasks.sleep(0.5)
    if not View.isActive(photo) then
        if not View.selectOnly(photo, { allowSourceSwitch = false, quick = 2, view = view }) then
            return false, "selection_failed"
        end
    end
    return true, nil
end

function View.restore(view)
    local warnings = {}
    if not view then
        return warnings
    end
    local cat = catalog()
    if view.sourceSwitched and view.sources then
        local sources = view.sources
        if type(sources) == "table" and #sources == 1 and type(sources[1]) == "string" then
            sources = sources[1]
        end
        local ok = LrTasks.pcall(function() cat:setActiveSources(sources) end)
        if not ok then
            warnings[#warnings + 1] = "could not restore the previous source"
        end
        LrTasks.sleep(0.5)
    end
    if view.active then
        local activeId = Photos.idOf(view.active)
        local wanted = #view.selection
        local elapsed = 0
        local sinceSet = 1.0
        local done = false
        while elapsed < 5 do
            if sinceSet >= 1.0 then
                sinceSet = 0
                LrTasks.pcall(function() cat:setSelectedPhotos(view.active, view.selection) end)
            end
            LrTasks.sleep(0.1)
            elapsed = elapsed + 0.1
            sinceSet = sinceSet + 0.1
            local t = targetPhoto()
            if t and Photos.idOf(t) == activeId and #targetPhotos() == wanted then
                done = true
                break
            end
        end
        if not done then
            warnings[#warnings + 1] = "could not restore the previous selection"
        end
    else
        LrTasks.pcall(LrSelection.selectNone)
        local elapsed = 0
        local streak = 0
        while elapsed < 3 and streak < 10 do
            LrTasks.sleep(0.1)
            elapsed = elapsed + 0.1
            if targetPhoto() == nil then
                streak = streak + 1
            else
                streak = 0
                LrTasks.pcall(LrSelection.selectNone)
            end
        end
        if streak < 10 then
            warnings[#warnings + 1] = "could not restore the previous empty selection"
        end
    end
    if view.moduleSwitched and view.module and View.currentModule() ~= view.module then
        LrTasks.pcall(LrApplicationView.switchToModule, view.module)
        local waited = 0
        while waited < 5 and View.currentModule() ~= view.module do
            LrTasks.sleep(0.2)
            waited = waited + 0.2
        end
        if View.currentModule() ~= view.module then
            warnings[#warnings + 1] = "could not switch back to the previous module"
        end
    end
    return warnings
end

return View
