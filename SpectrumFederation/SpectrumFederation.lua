-- Grab the namespace
local addonName, SF = ...

-- Create an Event Frame for Addon Initialization
local EventFrame = CreateFrame("Frame")

-- Register the Player Login Event
EventFrame:RegisterEvent("PLAYER_LOGIN")

-- Script to run when Player Login Event fires
EventFrame:SetScript("OnEvent", function(self, event, ...)
    if event == "PLAYER_LOGIN" then
        
        -- Initialize DebugDB
        if not SpectrumFederationDebugDB then
            SpectrumFederationDebugDB = {
                enabled = false,
                logs = {},
                maxEntries = 500
            }
        end
        SF.debugDB = SpectrumFederationDebugDB
        
        -- Initialize Debug System
        if SF.Debug then
            SF.Debug:Initialize()
            SF.Debug:Info("ADDON", "SpectrumFederation addon loaded")
        end

        -- A developer asked to measure this login (/sf perf login).
        if SF.PerfProbe then
            SF.PerfProbe:StartIfRequested()
        end

        -- Initialize Loot Helper Database
        if SF.InitializeLootHelperDatabase then
            SF:InitializeLootHelperDatabase()
            -- ADDON_LOADED starts the consumables runtime before this database exists.
            if SF.ConsumablesRuntime and SF.ConsumablesRuntime.CompleteDeferredProfileDeletes then
                SF.ConsumablesRuntime:CompleteDeferredProfileDeletes()
            end
        end

        -- Guild officer rank (independent of Guild Supplies datasets and Guild Info history).
        if SF.GuildOfficer and SF.GuildOfficer.Initialize then
            SF.GuildOfficer:Initialize(SpectrumFederationDB)
        end

        -- Guild Supplies staged root (independent of Loot Helper enablement/profile).
        if SF.GuildSupplies and SF.GuildSupplies.Initialize then
            SF.GuildSupplies:Initialize(SpectrumFederationDB)
        end

        -- Guild Info main/alt relationships (independent of Loot Helper and Guild Supplies).
        if SF.GuildInfo and SF.GuildInfo.Initialize then
            SF.GuildInfo:Initialize(SpectrumFederationDB)
        end

        -- Raid Signup season/tier roster plans (independent of Loot Helper profiles).
        if SF.RaidSignup and SF.RaidSignup.Initialize then
            SF.RaidSignup:Initialize(SpectrumFederationDB)
        end

        -- Enable Loot Helper Sync system (registers slash commands and event handlers)
        if SF.LootHelperSync and SF.LootHelperSync.Enable then
            SF.LootHelperSync:Enable()
            if SF.Debug then SF.Debug:Info("SYNC", "LootHelper Sync system enabled") end
        end

        -- Register Loot Helper slash commands
        if SF.RegisterLootHelperSlashCommands then
            SF:RegisterLootHelperSlashCommands()
        end

        if SF.VersionCheck and SF.VersionCheck.Enable then
            SF.VersionCheck:Enable()
        end

        -- Initialize Slash Commands
        if SF.InitializeSlashCommands then
            SF:InitializeSlashCommands()
            
            -- Register debug commands
            SF:RegisterSlashCommand("debug", function(args)
                args = args:trim():lower()
                
                if args == "on" or args == "enable" then
                    SF.Debug:SetEnabled(true)
                    SF:PrintSuccess("Debug logging enabled. Use '/sf debug show' to view logs.")
                elseif args == "off" or args == "disable" then
                    SF.Debug:SetEnabled(false)
                    SF:PrintInfo("Debug logging disabled")
                elseif args == "show" or args == "logs" or args == "" then
                    -- Open the settings window to the Debugging page
                    if SF.SettingsWindow and SF.SettingsWindow.ShowPage then
                        SF.SettingsWindow:ShowPage("debugging")
                    else
                        SF:PrintError("Settings Window is not available.")
                    end
                elseif args == "clear" then
                    if SF.debugDB and SF.debugDB.logs then
                        SF.debugDB.logs = {}
                        SF:PrintSuccess("Debug logs cleared")
                    end
                else
                    SF:PrintError("Unknown debug command. Use: on, off, show, clear")
                end
            end, "Debug logging controls (on/off/show/clear)")

            if SF.PerfProbe then
                SF.PerfProbe:RegisterCommand()
            end
        else
            if SF.Debug then SF.Debug:Warn("SLASH", "InitializeSlashCommands function not found") end
        end

        -- Unregister the Event after initialization
        self:UnregisterEvent("PLAYER_LOGIN")
    end
end)