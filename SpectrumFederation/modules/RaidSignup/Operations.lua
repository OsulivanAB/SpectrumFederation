-- Raid Signup local mutation APIs (#404).
local addonName, SF = ...

SF.RaidSignup = SF.RaidSignup or {}
local RS = SF.RaidSignup

local function Loc(key, default)
    if SF.LocaleText then
        return SF.LocaleText(key, default)
    end
    return default or key
end

local function DebugInfo(fmt, ...)
    if SF.Debug and SF.Debug.Info and SF.Debug.IsEnabled and SF.Debug:IsEnabled() then
        SF.Debug:Info("RAID_SIGNUP", fmt, ...)
    end
end

local function DebugWarn(fmt, ...)
    if SF.Debug and SF.Debug.Warn and SF.Debug.IsEnabled and SF.Debug:IsEnabled() then
        SF.Debug:Warn("RAID_SIGNUP", fmt, ...)
    end
end

--- One log line per local user mutation API outcome. No nickname/notes payloads.
local function LogMutation(op, status, reason, idHint)
    status = tostring(status or "rejected")
    if RS.Trace then
        RS.Trace("mutation:" .. op, idHint, nil, status)
    end
    local idPart = idHint and (" id=" .. tostring(idHint)) or ""
    if status == "accepted" or status == "duplicate" then
        if reason ~= nil and reason ~= "" then
            DebugInfo("%s %s reason=%s%s", op, status, tostring(reason), idPart)
        else
            DebugInfo("%s %s%s", op, status, idPart)
        end
    else
        DebugWarn("%s rejected reason=%s%s", op, tostring(reason or "unknown"), idPart)
    end
end

local function Notify(reason)
    if RS.NotifyLocalDurableChange then
        RS.NotifyLocalDurableChange(reason or "local")
    end
end

local function CurrentRecord(opts)
    opts = opts or {}
    local ctx = RS:GetCurrentContext()
    if not ctx.membershipReady or not ctx.guildKey then
        return nil, nil, ctx.reason or "not_ready", ctx
    end
    local record, root, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        return nil, nil, err or "not_ready", ctx
    end
    return record, root, nil, ctx
end

--- Ephemeral draft helpers (UI/tests). Never persist incomplete drafts.
function RS.MakeDraft(planId)
    return {
        planId = planId,
        nickname = "",
        nicknameCommitted = false,
        classFile = nil,
        specId = nil,
        notes = "",
        phase = "class", -- class | spec | complete
    }
end

function RS.MakeAltDraft(entry)
    return {
        entryId = entry and entry.entryId or nil,
        planId = entry and entry.planId or nil,
        nickname = entry and entry.nickname or "",
        classFile = nil,
        specId = nil,
        mainClass = entry and entry.mainClass or nil,
        mainSpec = entry and entry.mainSpec or nil,
        phase = "class",
    }
end

function RS.DraftIsComplete(draft)
    if type(draft) ~= "table" then
        return false
    end
    return RS.IsCompleteEntryPayload(draft.nickname, draft.classFile, draft.specId)
end

--- True when nickname+class+spec are filled and the nickname input was committed
-- (Enter / focus-loss). Typing the first character after class/spec must not save.
function RS.DraftReadyToPersist(draft)
    if not RS.DraftIsComplete(draft) then
        return false
    end
    return draft.nicknameCommitted == true
end

function RS.CommitDraftNickname(draft)
    if type(draft) ~= "table" then
        return draft, false
    end
    local nick = type(draft.nickname) == "string" and draft.nickname or ""
    if strtrim then
        nick = strtrim(nick)
    else
        nick = (nick:gsub("^%s+", ""):gsub("%s+$", ""))
    end
    draft.nickname = nick
    draft.nicknameCommitted = nick ~= ""
    return draft, draft.nicknameCommitted
end

function RS.AltDraftIsComplete(draft)
    if type(draft) ~= "table" then
        return false
    end
    if not draft.classFile or not draft.specId then
        return false
    end
    local _, _, err = RS.ValidateAlternative(draft.mainClass, draft.mainSpec, draft.classFile, draft.specId)
    return err == nil
end

--- Apply class/spec/nickname to a draft. Completeness is independent of input order.
-- Nickname text edits clear nicknameCommitted until CommitDraftNickname.
function RS.UpdateDraftField(draft, field, value)
    if type(draft) ~= "table" then
        return draft, false
    end
    if field == "nickname" then
        draft.nickname = type(value) == "string" and value or ""
        draft.nicknameCommitted = false
    elseif field == "classFile" then
        -- nil clears class+spec and returns to class picking (nickname/notes kept).
        draft.classFile = value
        draft.specId = nil
        draft.phase = value and "spec" or "class"
    elseif field == "specId" then
        draft.specId = tonumber(value)
        if draft.classFile and draft.specId then
            draft.phase = "complete"
        end
    elseif field == "notes" then
        draft.notes = type(value) == "string" and value or ""
    end
    local complete = RS.DraftIsComplete(draft)
    if complete then
        draft.phase = "complete"
    elseif draft.classFile and not draft.specId then
        draft.phase = "spec"
    elseif not draft.classFile then
        draft.phase = "class"
    end
    return draft, complete
end

function RS.UpdateAltDraftField(draft, field, value)
    if type(draft) ~= "table" then
        return draft, false
    end
    if field == "classFile" then
        draft.classFile = value
        draft.specId = nil
        draft.phase = value and "spec" or "class"
    elseif field == "specId" then
        draft.specId = tonumber(value)
    end
    local complete = RS.AltDraftIsComplete(draft)
    if complete then
        draft.phase = "complete"
    elseif draft.classFile and not draft.specId then
        draft.phase = "spec"
    else
        draft.phase = "class"
    end
    return draft, complete
end

function RS.IsAltSpecDisabled(draft, specId)
    if type(draft) ~= "table" then
        return false
    end
    return draft.classFile
        and draft.mainClass
        and string.upper(tostring(draft.classFile)) == string.upper(tostring(draft.mainClass))
        and tonumber(specId) == tonumber(draft.mainSpec)
end

function RS.FormatMutationFeedback(status, reason)
    status = tostring(status or "rejected")
    reason = reason and tostring(reason) or ""
    if status == "accepted" then
        return Loc("RAID_SIGNUP_STATUS_ACCEPTED", "Raid Signup updated."), "success"
    end
    if status == "duplicate" then
        return Loc("RAID_SIGNUP_STATUS_DUPLICATE", "No change — already up to date."), "info"
    end

    local map = {
        unauthorized = Loc("RAID_SIGNUP_ERR_UNAUTHORIZED", "You are not allowed to make that change."),
        policy_unknown = Loc("RAID_SIGNUP_ERR_POLICY_UNKNOWN", "Officer rank is not available yet."),
        policy_invalid = Loc("RAID_SIGNUP_ERR_POLICY_INVALID", "Officer rank needs Guild Master recovery."),
        preview_non_admin = Loc("RAID_SIGNUP_ERR_PREVIEW", "Preview as Non-Admin is active for officer actions."),
        not_ready = Loc("RAID_SIGNUP_ERR_NOT_READY", "Guild membership is not ready yet."),
        plan_archived = Loc("RAID_SIGNUP_ERR_ARCHIVED", "That signup sheet is inactive and read-only."),
        plan_missing = Loc("RAID_SIGNUP_ERR_PLAN_MISSING", "That roster plan no longer exists."),
        incomplete = Loc("RAID_SIGNUP_ERR_INCOMPLETE", "Nickname, class, and spec are all required."),
        invalid_class = Loc("RAID_SIGNUP_ERR_CLASS", "Choose a valid class."),
        invalid_spec = Loc("RAID_SIGNUP_ERR_SPEC", "Choose a valid specialization for that class."),
        duplicate_spec = Loc("RAID_SIGNUP_ERR_DUP_SPEC", "The alternative cannot match the main class and spec."),
        stale_entry = Loc("RAID_SIGNUP_ERR_STALE", "That entry changed remotely. Your edit was not applied."),
        stale_plan = Loc("RAID_SIGNUP_ERR_STALE_PLAN", "That plan changed remotely. Your edit was not applied."),
        wrong_guild = Loc("RAID_SIGNUP_ERR_WRONG_GUILD", "Guild context changed; the action was not applied."),
        missing_entry = Loc("RAID_SIGNUP_ERR_MISSING_ENTRY", "That signup entry no longer exists."),
        plan_entries_overflow = Loc("RAID_SIGNUP_ERR_PLAN_ENTRIES_OVERFLOW", "This signup sheet is full. Remove a signup before adding another."),
        invalid_notes = Loc("RAID_SIGNUP_ERR_INVALID_NOTES", "Notes are too long or contain invalid text."),
        plans_overflow = Loc("RAID_SIGNUP_ERR_PLANS_OVERFLOW", "The maximum number of roster plans has been reached."),
        entries_overflow = Loc("RAID_SIGNUP_ERR_ENTRIES_OVERFLOW", "The maximum number of signup entries has been reached."),
        empty_name = Loc("RAID_SIGNUP_ERR_EMPTY_NAME", "A non-blank name is required."),
        deleted_final = Loc("RAID_SIGNUP_ERR_DELETED_FINAL", "That signup entry was deleted and cannot be restored."),
        nickname_incomplete = Loc("RAID_SIGNUP_ERR_NICK_INCOMPLETE", "Finish typing the nickname, then press Enter."),
        plan_immutable = Loc("RAID_SIGNUP_ERR_PLAN_IMMUTABLE", "Signup entries cannot move between roster plans."),
    }
    local msg = map[reason]
    if msg then
        return msg, "error"
    end
    if reason ~= "" then
        return Loc("RAID_SIGNUP_STATUS_REJECTED", "Change was not applied (%s)."):format(reason), "error"
    end
    return Loc("RAID_SIGNUP_STATUS_REJECTED_GENERIC", "Change was not applied."), "error"
end

function RS:CreatePlan(name, opts)
    opts = opts or {}
    local okAuth, authReason, ctx = RS:_AuthorizeOfficer(opts)
    if not okAuth then
        LogMutation("CreatePlan", "rejected", authReason)
        return "rejected", authReason
    end
    local planName = RS.NormalizePlanName(name)
    if not planName then
        LogMutation("CreatePlan", "rejected", "empty_name")
        return "rejected", "empty_name"
    end
    local record, root, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        LogMutation("CreatePlan", "rejected", err or "not_ready")
        return "rejected", err or "not_ready"
    end
    local ver, verErr = RS.AllocateVer(root, nil)
    if not ver then
        LogMutation("CreatePlan", "rejected", verErr or "revision_exhausted")
        return "rejected", verErr or "revision_exhausted"
    end
    -- `at` tracks the last mutation; `createdAt` is immutable creation time
    -- used for default sheet selection (rename/activation must not change it).
    local now = (GetServerTime and GetServerTime()) or (time and time()) or 0
    local plan = {
        planId = RS.NewId("plan"),
        name = planName,
        archived = false,
        createdBy = ctx.actorGuid,
        ver = ver,
        at = now,
        createdAt = now,
    }
    local status, detail = RS.MergePlan(record, plan, { remote = false })
    if status == "accepted" then
        record.selectedPlanId = plan.planId
        Notify("local")
    end
    LogMutation("CreatePlan", status, detail or plan.planId, plan.planId)
    return status, detail or plan.planId, plan.planId
end

function RS:RenamePlan(planId, name, opts)
    opts = opts or {}
    local okAuth, authReason, ctx = RS:_AuthorizeOfficer(opts)
    if not okAuth then
        LogMutation("RenamePlan", "rejected", authReason, planId)
        return "rejected", authReason
    end
    local planName = RS.NormalizePlanName(name)
    if not planName then
        LogMutation("RenamePlan", "rejected", "empty_name", planId)
        return "rejected", "empty_name"
    end
    local record, root, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        LogMutation("RenamePlan", "rejected", err or "not_ready", planId)
        return "rejected", err or "not_ready"
    end
    local prev = record.plans[planId]
    if type(prev) ~= "table" then
        LogMutation("RenamePlan", "rejected", "plan_missing", planId)
        return "rejected", "plan_missing"
    end
    if prev.archived then
        LogMutation("RenamePlan", "rejected", "plan_archived", planId)
        return "rejected", "plan_archived"
    end
    if opts.expectedVer and RS.CompareVer(prev.ver, opts.expectedVer) ~= 0 then
        LogMutation("RenamePlan", "rejected", "stale_plan", planId)
        return "rejected", "stale_plan"
    end
    local ver = RS.AllocateVer(root, prev.ver)
    if not ver then
        LogMutation("RenamePlan", "rejected", "revision_exhausted", planId)
        return "rejected", "revision_exhausted"
    end
    local plan = RS.ClonePlan(prev)
    plan.name = planName
    plan.ver = ver
    plan.at = (GetServerTime and GetServerTime()) or (time and time()) or 0
    local status, detail = RS.MergePlan(record, plan, { remote = false })
    if status == "accepted" then
        Notify("local")
    end
    LogMutation("RenamePlan", status, detail, planId)
    return status, detail
end

function RS:SetPlanArchived(planId, archived, opts)
    opts = opts or {}
    local okAuth, authReason, ctx = RS:_AuthorizeOfficer(opts)
    if not okAuth then
        LogMutation("SetPlanArchived", "rejected", authReason, planId)
        return "rejected", authReason
    end
    local record, root, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        LogMutation("SetPlanArchived", "rejected", err or "not_ready", planId)
        return "rejected", err or "not_ready"
    end
    local prev = record.plans[planId]
    if type(prev) ~= "table" then
        LogMutation("SetPlanArchived", "rejected", "plan_missing", planId)
        return "rejected", "plan_missing"
    end
    if opts.expectedVer and RS.CompareVer(prev.ver, opts.expectedVer) ~= 0 then
        LogMutation("SetPlanArchived", "rejected", "stale_plan", planId)
        return "rejected", "stale_plan"
    end
    local want = archived and true or false
    if (prev.archived and true or false) == want then
        LogMutation("SetPlanArchived", "duplicate", "noop", planId)
        return "duplicate", "noop"
    end
    local ver = RS.AllocateVer(root, prev.ver)
    if not ver then
        LogMutation("SetPlanArchived", "rejected", "revision_exhausted", planId)
        return "rejected", "revision_exhausted"
    end
    local plan = RS.ClonePlan(prev)
    plan.archived = want
    plan.ver = ver
    plan.at = (GetServerTime and GetServerTime()) or (time and time()) or 0
    local status, detail = RS.MergePlan(record, plan, { remote = false })
    if status == "accepted" then
        Notify("local")
    end
    LogMutation("SetPlanArchived", status, detail, planId)
    return status, detail
end

function RS:DeletePlan(planId, opts)
    opts = opts or {}
    local okAuth, authReason, ctx = RS:_AuthorizeOfficer(opts)
    if not okAuth then
        LogMutation("DeletePlan", "rejected", authReason, planId)
        return "rejected", authReason
    end
    local record, _, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then return "rejected", err or "not_ready" end
    if RS.IsPlanDeleted(record, planId) then return "duplicate", "plan_deleted" end
    local target = record.plans[planId]
    if type(target) ~= "table" then return "rejected", "plan_missing" end
    if (opts.requireSelected and record.selectedPlanId ~= planId)
        or (opts.expectedVer and RS.CompareVer(target.ver, opts.expectedVer) ~= 0) then
        return "rejected", "stale_plan"
    end
    local status, detail = RS.ApplyPlanDeletion(record, planId)
    if status == "accepted" then Notify("local") end
    LogMutation("DeletePlan", status, detail, planId)
    return status, detail
end

function RS:SelectPlan(planId, opts)
    opts = opts or {}
    local okAuth, authReason, ctx = RS:_AuthorizeMembership(opts)
    if not okAuth then
        LogMutation("SelectPlan", "rejected", authReason, planId)
        return "rejected", authReason
    end
    local record, _, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        LogMutation("SelectPlan", "rejected", err or "not_ready", planId)
        return "rejected", err or "not_ready"
    end
    if planId ~= nil and type(record.plans[planId]) ~= "table" then
        LogMutation("SelectPlan", "rejected", "plan_missing", planId)
        return "rejected", "plan_missing"
    end
    record.selectedPlanId = planId
    -- Local UI preference only — not gossiped.
    if RS.NotifyUI then
        RS.NotifyUI("select")
    end
    LogMutation("SelectPlan", "accepted", "selected", planId)
    return "accepted", "selected"
end

local function AssertPlanOpen(record, planId)
    local plan = record.plans[planId]
    if type(plan) ~= "table" then
        return nil, "plan_missing"
    end
    if plan.archived then
        return nil, "plan_archived"
    end
    return plan
end

function RS:UpsertEntry(fields, opts)
    opts = opts or {}
    fields = fields or {}
    local okAuth, authReason, ctx = RS:_AuthorizeMembership(opts)
    if not okAuth then
        LogMutation("UpsertEntry", "rejected", authReason, fields.entryId)
        return "rejected", authReason
    end
    local record, root, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        LogMutation("UpsertEntry", "rejected", err or "not_ready", fields.entryId)
        return "rejected", err or "not_ready"
    end

    local entryId = fields.entryId
    local prev = entryId and record.entries[entryId] or nil
    local planId = fields.planId or record.selectedPlanId
    if prev then
        if prev.deleted then
            LogMutation("UpsertEntry", "rejected", "missing_entry", entryId)
            return "rejected", "missing_entry"
        end
        -- Existing entryIds cannot change plan membership (no move operation).
        if type(prev.planId) == "string" and planId ~= prev.planId then
            LogMutation("UpsertEntry", "rejected", "plan_immutable", entryId)
            return "rejected", "plan_immutable"
        end
        planId = prev.planId
    end

    local plan, planErr = AssertPlanOpen(record, planId)
    if not plan then
        LogMutation("UpsertEntry", "rejected", planErr, entryId)
        return "rejected", planErr
    end

    local nickname = RS.NormalizeNickname(fields.nickname)
    local mainClass, mainSpec, selErr = RS.ValidateMainSelection(fields.mainClass, fields.mainSpec)
    if not nickname or selErr then
        LogMutation("UpsertEntry", "rejected", selErr or "incomplete", entryId)
        return "rejected", selErr or "incomplete"
    end

    local notes = RS.NormalizeNotes(fields.notes)
    if notes == nil then
        LogMutation("UpsertEntry", "rejected", "invalid_notes", entryId)
        return "rejected", "invalid_notes"
    end

    local altClass, altSpec = nil, nil
    if fields.clearAlt then
        altClass, altSpec = nil, nil
    elseif fields.altClass ~= nil or fields.altSpec ~= nil then
        local aClass, aSpec, altErr = RS.ValidateAlternative(mainClass, mainSpec, fields.altClass, fields.altSpec)
        if altErr then
            LogMutation("UpsertEntry", "rejected", altErr, entryId)
            return "rejected", altErr
        end
        altClass, altSpec = aClass, aSpec
    end

    if prev then
        local caps = RS:GetCapabilities()
        local mayEdit, mayReason = RS.CanEditEntry(caps, ctx.actorGuid, prev)
        if not mayEdit then
            LogMutation("UpsertEntry", "rejected", mayReason or "unauthorized", entryId)
            return "rejected", mayReason or "unauthorized"
        end
        if opts.expectedVer and RS.CompareVer(prev.ver, opts.expectedVer) ~= 0 then
            LogMutation("UpsertEntry", "rejected", "stale_entry", entryId)
            return "rejected", "stale_entry"
        end
        -- Preserve alternative when not explicitly provided/cleared.
        if not fields.clearAlt and fields.altClass == nil and fields.altSpec == nil then
            altClass, altSpec = prev.altClass, prev.altSpec
            if altClass and altSpec and RS.SelectionEqual(mainClass, mainSpec, altClass, altSpec) then
                LogMutation("UpsertEntry", "rejected", "duplicate_spec", entryId)
                return "rejected", "duplicate_spec"
            end
        end
    else
        entryId = RS.NewId("entry")
        prev = nil
    end

    local ver = RS.AllocateVer(root, prev and prev.ver or nil)
    if not ver then
        LogMutation("UpsertEntry", "rejected", "revision_exhausted", entryId)
        return "rejected", "revision_exhausted"
    end

    local entry = {
        entryId = entryId,
        planId = planId,
        nickname = nickname,
        mainClass = mainClass,
        mainSpec = mainSpec,
        notes = notes,
        creatorGuid = prev and prev.creatorGuid or ctx.actorGuid,
        deleted = false,
        ver = ver,
        at = (GetServerTime and GetServerTime()) or (time and time()) or 0,
    }
    if altClass and altSpec then
        entry.altClass = altClass
        entry.altSpec = altSpec
    end

    local status, detail = RS.MergeEntry(record, entry, { remote = false })
    if status == "accepted" then
        Notify("local")
    end
    LogMutation("UpsertEntry", status, detail, entryId)
    return status, detail, entryId
end

function RS:RemoveAlternative(entryId, opts)
    opts = opts or {}
    local okAuth, authReason, ctx = RS:_AuthorizeMembership(opts)
    if not okAuth then
        LogMutation("RemoveAlternative", "rejected", authReason, entryId)
        return "rejected", authReason
    end
    local record, root, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        LogMutation("RemoveAlternative", "rejected", err or "not_ready", entryId)
        return "rejected", err or "not_ready"
    end
    local prev = record.entries[entryId]
    if type(prev) ~= "table" or prev.deleted then
        LogMutation("RemoveAlternative", "rejected", "missing_entry", entryId)
        return "rejected", "missing_entry"
    end
    local plan = record.plans[prev.planId]
    if type(plan) == "table" and plan.archived then
        LogMutation("RemoveAlternative", "rejected", "plan_archived", entryId)
        return "rejected", "plan_archived"
    end
    local caps = RS:GetCapabilities()
    local mayEdit, mayReason = RS.CanEditEntry(caps, ctx.actorGuid, prev)
    if not mayEdit then
        LogMutation("RemoveAlternative", "rejected", mayReason or "unauthorized", entryId)
        return "rejected", mayReason or "unauthorized"
    end
    if not prev.altClass then
        LogMutation("RemoveAlternative", "duplicate", "noop", entryId)
        return "duplicate", "noop"
    end
    if opts.expectedVer and RS.CompareVer(prev.ver, opts.expectedVer) ~= 0 then
        LogMutation("RemoveAlternative", "rejected", "stale_entry", entryId)
        return "rejected", "stale_entry"
    end
    local ver = RS.AllocateVer(root, prev.ver)
    if not ver then
        LogMutation("RemoveAlternative", "rejected", "revision_exhausted", entryId)
        return "rejected", "revision_exhausted"
    end
    local entry = {
        entryId = prev.entryId,
        planId = prev.planId,
        nickname = prev.nickname,
        mainClass = prev.mainClass,
        mainSpec = prev.mainSpec,
        notes = prev.notes or "",
        creatorGuid = prev.creatorGuid,
        deleted = false,
        ver = ver,
        at = (GetServerTime and GetServerTime()) or (time and time()) or 0,
    }
    local status, detail = RS.MergeEntry(record, entry, { remote = false })
    if status == "accepted" then
        Notify("local")
    end
    LogMutation("RemoveAlternative", status, detail, entryId)
    return status, detail
end

function RS:DeleteEntry(entryId, opts)
    opts = opts or {}
    local okAuth, authReason, ctx = RS:_AuthorizeMembership(opts)
    if not okAuth then
        LogMutation("DeleteEntry", "rejected", authReason, entryId)
        return "rejected", authReason
    end
    local record, root, err = RS:EnsureGuildRecord(ctx.guildKey)
    if not record then
        LogMutation("DeleteEntry", "rejected", err or "not_ready", entryId)
        return "rejected", err or "not_ready"
    end
    local prev = record.entries[entryId]
    if type(prev) ~= "table" or prev.deleted then
        LogMutation("DeleteEntry", "rejected", "missing_entry", entryId)
        return "rejected", "missing_entry"
    end
    local plan = record.plans[prev.planId]
    if type(plan) == "table" and plan.archived then
        LogMutation("DeleteEntry", "rejected", "plan_archived", entryId)
        return "rejected", "plan_archived"
    end
    local caps = RS:GetCapabilities()
    local mayEdit, mayReason = RS.CanEditEntry(caps, ctx.actorGuid, prev)
    if not mayEdit then
        LogMutation("DeleteEntry", "rejected", mayReason or "unauthorized", entryId)
        return "rejected", mayReason or "unauthorized"
    end
    if opts.expectedVer and RS.CompareVer(prev.ver, opts.expectedVer) ~= 0 then
        LogMutation("DeleteEntry", "rejected", "stale_entry", entryId)
        return "rejected", "stale_entry"
    end
    local ver = RS.AllocateVer(root, prev.ver)
    if not ver then
        LogMutation("DeleteEntry", "rejected", "revision_exhausted", entryId)
        return "rejected", "revision_exhausted"
    end
    local tomb = RS.CloneEntry(prev)
    tomb.deleted = true
    tomb.ver = ver
    tomb.at = (GetServerTime and GetServerTime()) or (time and time()) or 0
    local status, detail = RS.MergeEntry(record, tomb, { remote = false, allowArchived = false })
    if status == "accepted" then
        Notify("local")
    end
    LogMutation("DeleteEntry", status, detail, entryId)
    return status, detail
end

--- Convenience read helpers for UI/tests.
function RS:GetActiveGuildRecord()
    local ctx = RS:GetCurrentContext()
    if not ctx.guildKey then
        return nil, ctx.reason or "not_ready", ctx
    end
    local record, err = RS:EnsureGuildRecord(ctx.guildKey)
    return record, err, ctx
end

function RS:GetSelectedPlanId()
    local record = select(1, RS:GetActiveGuildRecord())
    return record and record.selectedPlanId or nil
end

--- Default sheet to view when Raid Signup is opened: newest-created active
--- sheet, else newest-created inactive sheet, else nil (empty state).
function RS:GetDefaultPlanId()
    local record = select(1, RS:GetActiveGuildRecord())
    return RS.PickDefaultPlanId(record)
end

function RS:GetSortedPlans(all)
    local record = select(1, RS:GetActiveGuildRecord())
    if not record then
        return {}
    end
    return RS.ListPlans(record, { all = all and true or false, includeArchived = all and true or false })
end

function RS:GetSortedEntries(planId)
    local record = select(1, RS:GetActiveGuildRecord())
    if not record then
        return {}
    end
    planId = planId or record.selectedPlanId
    if not planId then
        return {}
    end
    return RS.ListEntries(record, planId)
end

--- Direct read-only lookup of one live entry on the selected sheet of the
-- active guild (no enumeration, clone-all or sort). Returns a clone or nil,
-- plus whether that sheet exists and is active (not archived).
function RS:GetSelectedPlanEntry(entryId)
    if type(entryId) ~= "string" then
        return nil
    end
    local record = select(1, RS:GetActiveGuildRecord())
    if not record or type(record.entries) ~= "table" or not record.selectedPlanId then
        return nil
    end
    local entry = record.entries[entryId]
    if type(entry) ~= "table" or entry.deleted or entry.planId ~= record.selectedPlanId then
        return nil
    end
    local plan = type(record.plans) == "table" and record.plans[record.selectedPlanId] or nil
    return RS.CloneEntry(entry), type(plan) == "table" and not plan.archived
end

function RS:GetPlanSummary(planId)
    local record = select(1, RS:GetActiveGuildRecord())
    if not record then
        return RS.BuildSummary({})
    end
    planId = planId or record.selectedPlanId
    if not planId then
        return RS.BuildSummary({})
    end
    return RS.SummaryForPlan(record, planId)
end
