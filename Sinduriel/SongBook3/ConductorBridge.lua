-- ConductorBridge 0.11.2, for Sinduriel SongBook3 v1.26.0.
-- Import AFTER SongBook3Window is constructed. Writes only through Turbine.PluginData.
import "Turbine.Gameplay";

local function Print(s) Turbine.Shell.WriteLine("Conductor: " .. tostring(s)); end
local function Clean(s)
    s = tostring(s or "");
    s = string.gsub(s, "%%", "_");
    return string.gsub(s, "[\r\n]", " ");
end
local function Main()
    return Sinduriel and Sinduriel.SongBook3 and Sinduriel.SongBook3.Windows
        and Sinduriel.SongBook3.Windows.Main or nil;
end
local function Window()
    -- Both objects are part of the SongBook3 module, never rely on Lua globals.
    local m = Main();
    -- Main.lua creates this window in the plugin top-level environment.
    return songBook3Window or (m and m.songBook3Window) or nil;
end
local function SongPath(song)
    local m = Main();
    if not m or type(m.SongBook3SongPath) ~= "function" then
        error("SongBook3 path helper unavailable");
    end
    return m.SongBook3SongPath(song);
end

local latest = nil;
local saving = false;
local queued = nil;
local token = ""; -- Only ever set by a deliberate /conductor identify <nonce> command.
local modeObserved = false;
local pad, active;
local PadError, PadReady, SameSelection, HidePad;
local FollowUpdate, FollowVerified, FollowMiss;
local selectionGuard;
local localReadyTrack = nil; -- Text from THIS client's localized game-ready chat line.
local function TrackKey(value)
    return string.lower(string.gsub(tostring(value or ""), "[^%w]", ""));
end

local function Snapshot()
    local m = Main();
    local w = Window();
    local player = Turbine.Gameplay.LocalPlayer:GetInstance();
    if not player then error("LocalPlayer unavailable"); end
    local instrument = "No instrument";
    local equipment = player:GetEquipment();
    if equipment then
        local item = equipment:GetItem(Turbine.Gameplay.Equipment.Instrument);
        if item then instrument = item:GetName(); end
    end
    local songs = m and m.SongDB and m.SongDB.Songs;
    local song = type(songs) == "table" and songs[m.selectedSongIndex or -1] or nil;
    local path = song and SongPath(song) or "";
    local track = 0;
    if song and w and type(w.SelectedTrackIndex) == "function" then
        local index = w:SelectedTrackIndex(m.selectedTrack);
        local part = index and song.Tracks and song.Tracks[index];
        if part then track = tonumber(part.Id) or 0; end
    end
    local musicMode = "unknown";
    if modeObserved and w then
        musicMode = w.timerInMusicMode == true and "observed-on" or "observed-off";
    end
    local ready = "unconfirmed";
    -- PlayerSynced changes only on a local game chat ready event. Require the
    -- same current song and track, NOT remote players' sync reports.
    if song and m and m.PlayerSynced == 1 then
        local selectedIndex = w and type(w.SelectedTrackIndex) == "function"
            and w:SelectedTrackIndex(m.selectedTrack) or nil;
        local part = selectedIndex and song.Tracks and song.Tracks[selectedIndex];
        local exactReadyText = part and localReadyTrack ~= nil
            and TrackKey(part.Name) ~= "" and TrackKey(part.Name) == TrackKey(localReadyTrack);
        local songBookReady = m.selectedSongIndex == m.syncedSongIndex
            and m.selectedTrack == m.syncedTrack;
        if exactReadyText or songBookReady then ready = "ready"; end
    end
    -- CG2 remains a literal substring in LOTRO's Lua .plugindata file.
    return "CG2%" .. Clean(player:GetName()) .. "%" .. Clean(instrument) .. "%"
        .. Clean(path) .. "%" .. tostring(track) .. "%" .. musicMode .. "%"
        .. ready .. "%" .. token .. "%", player:GetName();
end

local function Write(value, verbose)
    saving = true;
    Turbine.PluginData.Save(Turbine.DataScope.Character, "ConductorStatus", value,
        function(ok, message)
            saving = false;
            if ok then
                latest = value;
                if verbose then Print("report SAVED"); end
            else
                Print("status save FAILED: " .. tostring(message));
            end
            if queued then
                local nextReport = queued;
                queued = nil;
                if nextReport.force or latest ~= nextReport.value then
                    Write(nextReport.value, nextReport.verbose);
                end
            end
        end);
end
local function Report(force, verbose)
    local value, name = Snapshot();
    if saving then
        if force or value ~= latest then queued = { value=value, force=force, verbose=verbose }; end
        return;
    end
    if not force and value == latest then return; end
    Write(value, verbose);
    if verbose then Print("report requested for " .. tostring(name)); end
end
local function SafeReport()
    local ok, err = pcall(function() Report(false, false); end);
    if not ok then Print("report ERROR: " .. tostring(err)); end
end
function conductorBridgeOnEquipmentChanged() if PadError and active and not active.follow then PadError("Equipment changed"); end; SafeReport(); end
function conductorBridgeOnSelectionChanged()
    -- SelectTrack is also invoked when SongBook rebuilds/highlights the same
    -- selection. A notification is not proof that the chosen part changed.
    if active and SameSelection and SameSelection() then
        SafeReport(); return;
    end
    localReadyTrack = nil;
    if PadError and active and not active.follow then PadError("Selection changed"); end;
    SafeReport();
end
-- ListBox selection notifications may arrive on a later UI frame. Ignore
-- callbacks generated by our transaction and equivalent delayed callbacks,
-- but allow a genuinely different user selection to execute normally.
function conductorBridgeIgnoreSelectionEvent(kind, index)
    if not selectionGuard then return false; end
    if selectionGuard.busy then return true; end
    local expected=selectionGuard[kind];
    if expected and expected.index==index and SameSelection and SameSelection() then return true; end
    selectionGuard=nil;
    if PadError and active and not active.follow then PadError("Selection changed"); end;
    return false;
end
function conductorBridgeOnSyncStateChanged() SafeReport(); end
function conductorBridgeOnLocalReady(trackName)
    localReadyTrack = trackName;
    if PadReady then PadReady(trackName); end;
    SafeReport();
end
function conductorBridgeOnPlaybackStarted()
    if PadError and active and not active.follow then PadError("Playback started"); end;
    localReadyTrack = nil;
    SafeReport();
end
function conductorBridgeOnMusicModeChanged()
    modeObserved = true;
    SafeReport();
end

local function LibraryState()
    local m = Main();
    local w = Window();
    local available = w ~= nil and type(w.SelectSong) == "function"
        and type(w.SelectTrack) == "function";
    local songs = m and m.SongDB and type(m.SongDB.Songs) == "table"
        and m.SongDB.Songs or nil;
    return available, songs;
end
local function Diagnose()
    local w, songs = LibraryState();
    Print("SongBook3 window=" .. (w and "ready" or "missing") .. ", library="
        .. (songs and (tostring(#songs) .. " songs") or "missing")
        .. "; use /conductor report to inspect character state.");
end
local warned = false;
local function Select(path, partId)
    local m = Main();
    local wReady, songs = LibraryState();
    local w = Window();
    if not wReady or not songs then
        if not warned then
            warned = true;
            Print("NOTE: SongBook selection skipped; window/library unavailable. /play sync still works.");
        end
        return;
    end
    warned = false;
    path = string.lower(string.gsub(path, "\\", "/"));
    path = string.gsub(path, "%.abc$", "");
    if string.sub(path, 1, 1) ~= "/" then path = "/" .. path; end
    local dbIndex = nil;
    for i, song in ipairs(songs) do
        if string.lower(SongPath(song)) == path then dbIndex = i; break; end
    end
    if not dbIndex then error("Song not found in SongBook3 library: " .. path); end
    local song = songs[dbIndex];
    local trackIndex = nil;
    for i, track in ipairs(song.Tracks or {}) do
        if tonumber(track.Id) == partId then trackIndex = i; break; end
    end
    if not trackIndex then error("Track X:" .. tostring(partId) .. " not found in " .. path); end
    local function VisibleRow()
        for i, dbId in ipairs(w.aFilteredIndices or {}) do
            if dbId == dbIndex then return i; end
        end
        return nil;
    end
    local row = VisibleRow();
    if not row then
        w:SelectDir(nil, song.Filepath, true);
        row = VisibleRow();
    end
    if not row then error("Song hidden by SongBook filters: " .. path); end
    -- SongBook's SelectSong updates internal selection but does not select the
    -- underlying ListBox row. SetSelectedIndex is what makes it highlighted.
    -- The ListBox callback may also call SelectSong; this is harmless here.
    if w.songlistBox and type(w.songlistBox.SetSelectedIndex) == "function" then
        w.songlistBox:SetSelectedIndex(row);
    end
    w:SelectSong(row);
    if w.songlistBox and type(w.SetListboxColours) == "function" then
        w:SetListboxColours(w.songlistBox);
    end
    w:SelectSetup(nil);
    local displayIndex = w.bShowReadyChars and trackIndex * 2 or trackIndex;
    if selectionGuard and selectionGuard.busy and w.tracklistBox and
       type(w.tracklistBox.SetSelectedIndex)=="function" then
        w.tracklistBox:SetSelectedIndex(displayIndex);
    end
    w:SelectTrack(displayIndex);
    if m.selectedSongIndex ~= dbIndex or
       w:SelectedTrackIndex(m.selectedTrack) ~= trackIndex then
        error("SongBook did not select requested track; no success reported");
    end
    Print("selected " .. path .. " X:" .. tostring(partId));
    Report(false, false);
    return song.Tracks[trackIndex].Name, dbIndex, trackIndex;
end

-- Native pad:
-- Marker carries a fresh challenge and phase. Java never clicks a stale button.
local phaseColors = { S=0xf4e316, W=0x157cf1, I=0x1bea52, D=0x9c30ec, E=0xf15715, T=0x36b7f9, F=0xf9a64a, M=0x8394b5 };
local function Paint(control, rgb)
    control:SetBackColor(Turbine.UI.Color(1, math.floor(rgb/65536)/255,
        (math.floor(rgb/256)%256)/255, (rgb%256)/255));
end
local function Nibble(n)
    local values = {32,104,176,248};
    return values[math.floor(n/4)+1]*65536 + values[n%4+1]*256 + 96;
end
local function Phase(p)
    if not pad or not active then return; end
    active.phase = p;
    active.expires = Turbine.Engine.GetLocalTime() + ((p=="D" or p=="E" or p=="M") and 8 or 25);
    Paint(pad.tiles[9], phaseColors[p]);
    -- Conductor has already read the DONE marker before moving the pointer
    -- over its phase tile. No third quickslot activation or chat is needed.
    pad.tiles[9]:SetMouseVisible(p=="D" or p=="M");
    pad.window:SetWantsUpdates(true);
    local label=({S="Sync", W="Waiting", I="Send sync info", D="Sent", E="Stopped", T="Select target", F="Follow", M="Unavailable"})[p];
    if active.follow and (p=="T" or p=="F") then label=label..": "..active.name; end
    pad.label:SetText(label);
end
local function ClearSlot()
    if pad then
        pad.slot:SetShortcut(Turbine.UI.Lotro.Shortcut(Turbine.UI.Lotro.ShortcutType.Undefined, ""));
    end
end
PadError = function(message)
    if not active or active.phase == "D" or active.phase == "E" or active.phase == "M" then return; end
    Phase("E"); ClearSlot();
    if pad.target then pad.target:SetVisible(false); pad.target:SetEntity(nil); end
    Print((active.follow and "native follow stopped: " or "native sync stopped: ") .. message);
end
SameSelection = function()
    if not active or active.follow then return false; end
    local m,w=Main(),Window();
    if not m or not w or not m.SongDB or not m.SongDB.Songs or
       m.selectedSongIndex~=active.song or m.selectedTrack~=active.track or w.iCurrentSetup then return false; end
    local song=m.SongDB.Songs[m.selectedSongIndex];
    local part=song and song.Tracks and song.Tracks[w:SelectedTrackIndex(m.selectedTrack)];
    return part and tonumber(part.Id)==active.part and SongPath(song)==active.path;
end
HidePad = function()
    selectionGuard=nil; active=nil;
    if pad then
        ClearSlot();
        if pad.target then pad.target:SetVisible(false); pad.target:SetEntity(nil); end
        pad.window:SetText("Conductor Sync");
        pad.window:SetWantsUpdates(false);
        pad.window:SetVisible(false);
    end
end
local function CreatePad()
    if pad then return; end
    -- Native LOTRO window frame/title bar matches other SongBook windows
    -- and can be dragged before syncing; its position is retained in-session.
    local window = Turbine.UI.Lotro.Window();
    window:SetSize(204,84); window:SetPosition(35,110); window:SetZOrder(1000);
    window:SetText("Conductor Sync"); window:SetOpacity(1);
    window:SetVisible(false);
    local slot = Turbine.UI.Lotro.Quickslot();
    slot:SetParent(window); slot:SetPosition(16,31); slot:SetSize(32,32);
    slot:SetZOrder(100); slot:SetAllowDrop(false); slot:SetVisible(true);
    local tiles = {};
    for i=1,10 do
        local t = Turbine.UI.Control();
        t:SetParent(window); t:SetPosition(16+(i-1)*8,31); t:SetSize(8,8);
        t:SetZOrder(110); t:SetMouseVisible(false); t:SetVisible(true); tiles[i]=t;
    end
    Paint(tiles[1],0x13eecc); Paint(tiles[2],0xf134d6); Paint(tiles[10],0xdd9b28);
    local label=Turbine.UI.Label();
    label:SetParent(window); label:SetPosition(52,43); label:SetSize(145,20);
    label:SetMouseVisible(false); label:SetVisible(true);
    pad={window=window,slot=slot,tiles=tiles,label=label};
    window.Update=function()
        if not active then return; end
        if active.follow then
            local ok, message=pcall(FollowUpdate);
            if not ok then PadError(tostring(message)); end
        end
        if not active then return; end
        if Turbine.Engine.GetLocalTime()>=active.expires then
            if active.phase~="D" and active.phase~="E" and active.phase~="M" then Print((active.follow and "native follow stopped: " or "native sync stopped: ") .. "Timed out"); end
            HidePad();
        end
    end;
    window.Closed=function()
        if active and active.phase~="D" and active.phase~="E" and active.phase~="M" then Print((active.follow and "native follow stopped: " or "native sync stopped: ") .. "Pad closed"); end
        HidePad();
    end;
    tiles[9].MouseEnter=function()
        if active and (active.phase=="D" or active.phase=="M") then HidePad(); end
    end;
    slot.MouseClick=function(sender,args)
        if args.Button ~= Turbine.UI.MouseButton.Left or not active then return; end
        if active.follow then
            if active.phase=="F" then
                -- The game executes the native alias. This is dispatch evidence only.
                if not FollowVerified() then PadError("Target changed before follow"); return; end
                -- Do not remove the real shortcut inside the mouse callback:
                -- the game may execute it after the Lua handler has returned.
                Phase("W"); active.followSentAt=Turbine.Engine.GetLocalTime();
            end
            return;
        end
        local w=Window();
        if not SameSelection() then PadError("Selection changed"); return; end
        if active.phase=="S" then
            -- Same bookkeeping as the ordinary button; game executes the real alias.
            Phase("W"); active.waitingForReady=true; w:BeginPlaySync();
        elseif active.phase=="I" then
            -- Keep the alias unchanged until actual game chat echo.
            active.sentPending=true; Phase("W"); w.syncInfoSendPending=true;
        end
    end;
end
-- Named targeting shares the existing pad, but has independent marker phases.
-- Native EntityControl requires a real click.
local function FindMember(name)
    local player=Turbine.Gameplay.LocalPlayer:GetInstance();
    if not player or string.lower(player:GetName())==string.lower(name) then return nil; end
    local party=player:GetParty(); if not party then return nil; end
    local found=nil;
    for i=1,party:GetMemberCount() do
        local member=party:GetMember(i);
        if member and string.lower(member:GetName() or "")==string.lower(name) then
            if found then return nil; end
            -- Link-dead is exposed by PartyMember; if unavailable, do not pretend
            -- to know connection state. Exact target proof is still required.
            if type(member.IsLinkDead)=="function" and member:IsLinkDead() then return nil; end
            found=member;
        end
    end
    return found;
end
FollowVerified=function()
    if not active or not active.follow or not FindMember(active.name) then return false; end
    local player=Turbine.Gameplay.LocalPlayer:GetInstance();
    local target=player and player:GetTarget();
    return target~=nil and string.lower(target:GetName() or "")==string.lower(active.name);
end
FollowMiss=function(reason)
    if not active or not active.follow then return; end
    ClearSlot(); pad.slot:SetVisible(false);
    if pad.target then pad.target:SetVisible(false); pad.target:SetEntity(nil); end
    Phase("M"); Print("follow target unavailable: "..active.name.." ("..reason..")");
end
FollowUpdate=function()
    if not active or not active.follow then return; end
    if active.phase=="T" and not FindMember(active.name) then
        FollowMiss("not in current party or disconnected");
    elseif active.phase=="W" and active.followSentAt then
        if not FollowVerified() then PadError("Target lost during follow dispatch; check in game");
        elseif Turbine.Engine.GetLocalTime()-active.followSentAt>=0.30 then
            Phase("D"); ClearSlot(); Print("follow sent: "..active.name);
        end
    elseif active.phase=="W" then
        if FollowVerified() then
            pad.target:SetVisible(false); pad.target:SetEntity(nil);
            pad.slot:SetShortcut(Turbine.UI.Lotro.Shortcut(Turbine.UI.Lotro.ShortcutType.Alias,"/follow"));
            pad.slot:SetVisible(true); Phase("F");
        elseif Turbine.Engine.GetLocalTime()>=active.targetDeadline then
            FollowMiss("selection not confirmed");
        end
    elseif active.phase=="F" and not FollowVerified() then
        FollowMiss("target lost before follow");
    end
end
local function StartTarget(nonce,name)
    HidePad(); CreatePad();
    active={follow=true,nonce=nonce,name=name};
    pad.window:SetText("Conductor Follow");
    for i=1,6 do Paint(pad.tiles[i+2],Nibble(tonumber(string.sub(nonce,i,i),16))); end
    for i=1,10 do pad.tiles[i]:SetVisible(true); end
    pad.slot:SetVisible(false);
    local member=FindMember(name);
    if not member then FollowMiss("not in current party or disconnected"); pad.window:SetVisible(true); return; end
    if not pad.target then
        local control=Turbine.UI.Lotro.EntityControl();
        control:SetParent(pad.window); control:SetPosition(16,31); control:SetSize(32,32);
        control:SetZOrder(100); control:SetSelectionEnabled(true); control:SetContextMenuEnabled(false);
        control.MouseClick=function(sender,args)
            if args.Button~=Turbine.UI.MouseButton.Left or not active or not active.follow or active.phase~="T" then return; end
            Phase("W"); active.targetDeadline=Turbine.Engine.GetLocalTime()+2.5;
        end;
        pad.target=control;
    end
    pad.target:SetEntity(member); pad.target:SetVisible(true);
    Phase("T"); pad.window:SetVisible(true);
end
local function StartPad(nonce,path,part)
    HidePad();
    local m,w=Main(),Window();
    if not m or not w then error("Native sync unavailable; check SongBook3 1.26.0 and library"); end
    CreatePad();
    selectionGuard={busy=true};
    local ok,trackName,dbIndex,trackIndex=pcall(Select,path,part);
    if not ok then HidePad(); error(trackName); end
    if not trackName or not w.playSyncShortcut or type(w.BeginPlaySync)~="function" then
        HidePad(); error("Native sync unavailable; check SongBook3 1.26.0 and library");
    end
    local function remember(kind,box)
        if box and type(box.GetSelectedIndex)=="function" then
            selectionGuard[kind]={index=box:GetSelectedIndex()};
        end
    end
    remember("dir",w.dirlistBox); remember("song",w.songlistBox);
    remember("setup",w.listboxSetups); remember("track",w.tracklistBox);
    active={nonce=nonce,song=dbIndex,track=m.selectedTrack,name=trackName,part=part,
        path=SongPath(m.SongDB.Songs[dbIndex])};
    selectionGuard.busy=false;
    -- Validate the actual full SongDB part, not merely a repeated row number.
    if not SameSelection() or w:SelectedTrackIndex(m.selectedTrack)~=trackIndex then
        HidePad(); error("Native sync selection did not settle on the requested song and part");
    end
    for i=1,6 do Paint(pad.tiles[i+2],Nibble(tonumber(string.sub(nonce,i,i),16))); end
    for i=1,10 do pad.tiles[i]:SetVisible(true); end
    pad.slot:SetVisible(true); pad.slot:SetShortcut(w.playSyncShortcut);
    Phase("S"); pad.window:SetVisible(true);
end
PadReady = function(trackName)
    if not active or not active.waitingForReady or active.phase~="W" then return; end
    local a,b=TrackKey(active.name),TrackKey(trackName);
    if a=="" or b=="" or not (a==b or (#a>=55 and #b>=55 and string.sub(a,1,55)==string.sub(b,1,55))) then
        PadError("Ready event does not match selected track"); return;
    end
    local m,w=Main(),Window();
    if not SameSelection() or m.PlayerSynced~=1 or m.syncedSongIndex~=active.song or
       m.syncedTrack~=active.track or not w.currentSyncInfoAlias then
        PadError("No genuine SongBook sync-info alias"); return;
    end
    local payload=string.match(w.currentSyncInfoAlias,"(@SBL|[^<]+)");
    if not payload then PadError("No native sync-info payload"); return; end
    active.waitingForReady=false; active.payload=payload;
    pad.slot:SetShortcut(Turbine.UI.Lotro.Shortcut(Turbine.UI.Lotro.ShortcutType.Alias,w.currentSyncInfoAlias));
    Phase("I");
end
function conductorBridgeOnSyncInfoEcho(message)
    if not active or not active.sentPending or active.phase~="W" then return; end
    if SameSelection() and string.find(message,active.payload,1,true) then
        Phase("D"); ClearSlot();
    end
end

conductorBridgeCommand = Turbine.ShellCommand();
function conductorBridgeCommand:Execute(command, arguments)
    local args = tostring(arguments or "");
    local ok, err = pcall(function()
        if string.match(args, "^%s*report%s*$") then Report(true,true); return; end
        if string.match(args, "^%s*diagnose%s*$") then Diagnose(); return; end
        local nonce = string.match(args, "^%s*identify%s+([0-9a-fA-F]+)%s*$");
        if nonce then
            if #nonce < 16 or #nonce > 64 then error("Identify token length must be 16..64 hex characters"); end
            token = string.lower(nonce);
            Report(true, true);
            return;
        end
        if string.match(args,"^%s*pad%s+hide%s*$") then
            HidePad(); return;
        end
        if string.match(args,"^%s*pad%s+show%s*$") then
            HidePad(); CreatePad();
            for i=1,10 do pad.tiles[i]:SetVisible(false); end
            pad.slot:SetVisible(false); pad.label:SetText("Move, then close");
            pad.window:SetVisible(true); return;
        end
        local targetNonce,targetName=string.match(args,"^%s*target%s+(%x+)%s+([^%s,;|]+)%s*$");
        if targetNonce and #targetNonce==6 and #targetName<=160 then
            local started,message=pcall(StartTarget,string.lower(targetNonce),targetName);
            if not started then
                if active and pad then PadError(tostring(message)); pad.window:SetVisible(true); else HidePad(); error(message); end
            end
            return;
        end
        local prepNonce, prepPath, prepPart = string.match(args,"^%s*prep%s+(%x+)%s+(.+)%s+|%s*(%d+)%s*$");
        if prepNonce and #prepNonce==6 then
            local started,message=pcall(StartPad,string.lower(prepNonce),prepPath,tonumber(prepPart));
            if not started then HidePad(); error(message); end
            return;
        end
        local path, part = string.match(args,"^%s*select%s+(.+)%s+|%s*(%d+)%s*$");
        if path and part then Select(path, tonumber(part)); return; end
        Print("usage: /conductor report | diagnose | identify <hex> | select /song | 1 | prep <6hex> /song | 1 | target <6hex> <name> | pad show/hide");
    end);
    if not ok then Print("ERROR: " .. tostring(err)); end
end
function conductorBridgeCommand:GetHelp()
    return "/conductor report | diagnose | identify <hex> | select /folder/song | 1 | prep <6hex> /song | 1 | target <6hex> <name> | pad show/hide";
end
function conductorBridgeCommand:GetShortHelp() return "Conductor bridge status and SongBook selection"; end
Turbine.Shell.AddCommand("conductor", conductorBridgeCommand);
Print("Bridge 0.11.2 loaded");
local ok, err = pcall(function() Report(true,false); end);
if not ok then Print("initial report ERROR: " .. tostring(err)); end
