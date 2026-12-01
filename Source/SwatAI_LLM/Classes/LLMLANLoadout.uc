class LLMLANLoadout extends Engine.Actor implements HTTP.ClientOwner;

import enum eClientError from HTTP.Client;
import enum Pocket from Engine.HandheldEquipment;

var LLMLANChatProbe Probe;
var HTTP.Client Client;
var bool bFinished, bRespawn;
var Pawn PreviousPawn;

function RequestFor(LLMLANChatProbe InProbe, optional Pawn InPreviousPawn)
{
    local HTTP.Message Message;
    local string URL;

    Probe = InProbe;
    PreviousPawn = InPreviousPawn;
    bRespawn = PreviousPawn != None;
    Client = Spawn(class'HTTP.Client');
    Message = Spawn(class'HTTP.Message');
    if (Client == None || Message == None)
    {
        FinishLoadout("", true);
        return;
    }

    Message.AddQueryString("team", string(Probe.Bot.PlayerReplicationInfo.Team.TeamIndex));
    Message.AddQueryString("bot_id", string(Probe.Bot.PlayerReplicationInfo.PlayerID));
    URL = "http://127.0.0.1:8000/swat-lan-loadout";
    if (bRespawn)
    {
        Message.AddQueryString("respawn", "1");
        SetTimer(12.0, false);
    }
    else
        SetTimer(25.0, false);
    Client.Send(Message, URL, 'POST', self, 1, false, true);
}

function bool ApplyLoadout(string Selection)
{
    local array<string> Items;
    local class<Actor> Classes[8];
    local SwatGamePlayerController Bot;
    local int i;
    local string ItemName;

    Items = class'Utils.StringUtils'.static.SplitWords(Selection, ",");
    if (Items.Length != 8)
        return false;
    for (i = 0; i < 8; ++i)
    {
        ItemName = Caps(Items[i]);
        if (i == 1 || i == 3)
        {
            if (InStr(ItemName, "SWATAMMO") != 0)
                return false;
        }
        else if (InStr(ItemName, "SWATEQUIPMENT") != 0
            && InStr(ItemName, "SWATPROTECTIVEEQUIPMENT") != 0)
            return false;
        Classes[i] = class<Actor>(DynamicLoadObject(Items[i], class'Class', true));
        if (Classes[i] == None)
            return false;
    }

    Bot = Probe.Bot;
    Bot.ServerSetMPLoadOutPocketWeapon(Pocket.Pocket_PrimaryWeapon, Classes[0], Classes[1]);
    Bot.ServerSetMPLoadOutPocketWeapon(Pocket.Pocket_SecondaryWeapon, Classes[2], Classes[3]);
    Bot.ServerSetMPLoadOutPocketItem(Pocket.Pocket_EquipOne, Classes[4]);
    Bot.ServerSetMPLoadOutPocketItem(Pocket.Pocket_EquipTwo, Classes[5]);
    Bot.ServerSetMPLoadOutPocketItem(Pocket.Pocket_BodyArmor, Classes[6]);
    Bot.ServerSetMPLoadOutPocketItem(Pocket.Pocket_HeadArmor, Classes[7]);
    return true;
}

function FinishLoadout(string Selection, bool bFallback)
{
    if (bFinished)
        return;
    bFinished = true;

    if (bRespawn)
    {
        if (!bFallback && !Level.Game.bGameEnded && Probe != None && Probe.Bot != None
            && Probe.RoundPawn == PreviousPawn
            && (Probe.Bot.Pawn == None || Probe.Bot.Pawn == PreviousPawn)
            && ApplyLoadout(class'Utils.StringUtils'.static.Strip(Selection)))
        {
            Probe.LoadoutSelection = "respawn_catalog";
            Probe.bLoadoutFallback = false;
            log("SwatAI_LLM: respawn loadout accepted for " $ Probe.Bot.PlayerReplicationInfo.PlayerName);
        }
        else
            log("SwatAI_LLM: respawn loadout kept");
        Destroy();
        return;
    }

    if (Probe != None && Probe.Bot != None)
    {
        Selection = class'Utils.StringUtils'.static.Strip(Selection);
        if (!ApplyLoadout(Selection))
        {
            bFallback = true;
            Selection = "SwatEquipment.MP5SMG,SwatAmmo.MP5SMG_FMJ,SwatEquipment.ColtM1911HG,"
                $ "SwatAmmo.ColtM1911HG_FMJ,SwatEquipment.FlashbangGrenade,SwatEquipment.Optiwand,"
                $ "SwatProtectiveEquipment.LightBodyArmor,SwatProtectiveEquipment.HelmetAndGoggles";
            if (!ApplyLoadout(Selection))
                Selection = "unavailable";
        }
        Probe.LoadoutSelection = "catalog";
        if (bFallback)
            Probe.LoadoutSelection = "default";
        Probe.bLoadoutFallback = bFallback;
        log("SwatAI_LLM: LAN loadout " $ Probe.Bot.PlayerReplicationInfo.PlayerName
            $ " selection=" $ Selection $ " fallback=" $ bFallback);
        Probe.Bot.ServerSetMPLoadOutSpecComplete();
        SwatGameInfo(Level.Game).SetPlayerReady(Probe.Bot);
    }
    Destroy();
}

function Timer()
{
    FinishLoadout("", true);
}

function OnRequestSuccess(int StatusCode, string Response, string Hostname, int Port)
{
    if (StatusCode == 200)
        FinishLoadout(Response, false);
    else
        FinishLoadout("", true);
}

function OnRequestFailure(eClientError ErrorCode, string ErrorMessage, string Hostname, int Port)
{
    FinishLoadout("", true);
}

event Destroyed()
{
    if (Client != None)
        Client.Destroy();
    Super.Destroyed();
}
