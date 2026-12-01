class LLMGameInfo extends SwatGame.SwatGameInfo;

var bool bLANRosterProbe;
var config bool bDoorTest, bLockedDoorTest;

var bool bLANStockChat;
var bool bLANProbeAttempted;
var array<LLMLANChatProbe> LANChatProbes;

event PostLogin(PlayerController NewPlayer)
{
    Super.PostLogin(NewPlayer);
    if (bLANStockChat && Level.NetMode == NM_DedicatedServer)
        log("SwatAI_LLM: LAN player completed PostLogin: " $ NewPlayer.PlayerReplicationInfo.PlayerName);
    if (Level.NetMode != NM_DedicatedServer || !bLANRosterProbe || bLANProbeAttempted)
        return;

    bLANProbeAttempted = true;
    AddLANProbeBot(0, "Gemma SWAT 1");
    AddLANProbeBot(0, "Gemma SWAT 2");
    AddLANProbeBot(1, "Gemma Suspect 1");
    AddLANProbeBot(1, "Gemma Suspect 2");
}

function AddLANProbeBot(int TeamID, string BotName)
{
    local SwatGamePlayerController Bot;
    local SwatPlayerReplicationInfo PRI;
    local SwatRepo Repo;
    local NetTeam Team;
    local LLMLANChatProbe Probe;
    local LLMLANLoadout LoadoutRequest;

    Repo = SwatRepo(Level.GetRepo());
    Team = GetTeamFromID(TeamID);
    if (Repo == None || Team == None)
    {
        log("SwatAI_LLM: LAN roster unavailable.");
        return;
    }
    Bot = Spawn(class'SwatGamePlayerController');
    if (Bot == None)
        return;

    PRI = SwatPlayerReplicationInfo(Bot.PlayerReplicationInfo);
    if (PRI == None)
    {
        Bot.Destroy();
        return;
    }

    Bot.GameReplicationInfo = GameReplicationInfo;
    Bot.SwatPlayerID = Repo.GetNewSwatPlayerID();
    Bot.SwatRepoPlayerItem = Repo.GetRepoPlayerItem(Bot.SwatPlayerID);
    Bot.SwatRepoPlayerItem.SetTeamID(TeamID);
    Bot.SwatRepoPlayerItem.bConnected = true;
    PRI.SwatPlayerID = Bot.SwatPlayerID;
    PRI.PlayerID = CurrentID++;
    PRI.bBot = true;
    PRI.SetPlayerName(BotName);
    SetPlayerTeam(Bot, TeamID);
    if (PRI.Team == Team)
    {
        log("SwatAI_LLM: LAN roster registered " $ PRI.PlayerName $ " team=" $ Team.TeamIndex);
        Probe = Spawn(class'LLMLANChatProbe');
        if (Probe != None)
        {
            Probe.Bot = Bot;
            Probe.bLockedDoorTest = bLockedDoorTest;
            Probe.bDoorTest = (bDoorTest || bLockedDoorTest) && TeamID == 0 && BotName == "Gemma SWAT 1";
            LANChatProbes[LANChatProbes.Length] = Probe;
            LoadoutRequest = Spawn(class'LLMLANLoadout');
            if (LoadoutRequest != None)
            {
                LoadoutRequest.RequestFor(Probe);
                return;
            }
        }
        Bot.ServerSetMPLoadOutSpecComplete();
        SetPlayerReady(Bot);
    }
}

function Killed(Controller Killer, Controller Killed, Pawn KilledPawn, class<DamageType> DamageType)
{
    local int I;
    local LLMLANChatProbe Probe;
    local LLMLANLoadout Request;

    Super.Killed(Killer, Killed, KilledPawn, DamageType);
    if (!bLANRosterProbe || bGameEnded || Killed == None || KilledPawn == None)
        return;

    for (I = 0; I < LANChatProbes.Length; ++I)
    {
        Probe = LANChatProbes[I];
        if (Probe == None || Probe.Bot != Killed || Probe.RoundPawn != KilledPawn)
            continue;
        Request = Spawn(class'LLMLANLoadout');
        if (Request != None)
            Request.RequestFor(Probe, KilledPawn);
        return;
    }
}

function RestartPlayer(Controller Participant)
{
    local int i;

    Super.RestartPlayer(Participant);
    if (!bLANRosterProbe || Participant == None || Participant.Pawn == None)
        return;

    for (i = 0; i < LANChatProbes.Length; ++i)
    {
        if (LANChatProbes[i] != None && LANChatProbes[i].Bot == Participant)
        {
            log("SwatAI_LLM: LAN pawn spawned for " $ Participant.PlayerReplicationInfo.PlayerName
                $ " location=" $ Participant.Pawn.Location);
            LANChatProbes[i].RequestSpawnSnapshot();
            return;
        }
    }
}

function BroadcastTeam(Controller Sender, coerce string Msg, optional name Type)
{
    local int i;

    Super.BroadcastTeam(Sender, Msg, Type);
    if (Type != 'TeamSay')
        return;
    for (i = 0; i < LANChatProbes.Length; ++i)
    {
        if (LANChatProbes[i] != None)
        {
            LANChatProbes[i].RememberTeamMessage(Sender, Msg);
            if (Msg ~= "LAN team test")
                LANChatProbes[i].RequestAck(Sender);
        }
    }
}

function PreBeginPlay()
{
    local Julia.Core ModCore;
    local LLMExtension ModExtension;

    if (Level.NetMode == NM_Standalone)
    {
        HUDType = "SwatAI_LLM.LLMHUD";
    }

    Super.PreBeginPlay();

    if (Level.NetMode == NM_Standalone)
    {
        Spawn(class'LLMExtension');
        Spawn(class'LLMOfficerObserver');
        return;
    }

    if (Level.NetMode == NM_DedicatedServer && bLANStockChat)
        return;

    if (Level.NetMode == NM_ListenServer || Level.NetMode == NM_DedicatedServer)
    {
        foreach DynamicActors(class'Julia.Core', ModCore)
        {
            break;
        }
        if (ModCore == None)
        {
            ModCore = Spawn(class'Julia.Core');
        }

        foreach DynamicActors(class'LLMExtension', ModExtension)
        {
            break;
        }
        if (ModExtension == None)
        {
            Spawn(class'LLMExtension');
        }
    }
}

event Broadcast(Actor Sender, coerce string Msg, optional name Type)
{
    local LLMExtension ModExtension;

    if (Level.NetMode == NM_Standalone && Type == 'Say'
        && Left(Msg, 4) ~= "!llm"
        && (Len(Msg) == 4 || Mid(Msg, 4, 1) == " "))
    {
        foreach DynamicActors(class'LLMExtension', ModExtension)
        {
            break;
        }

        if (ModExtension != None)
        {
            ModExtension.RequestAdvice(Mid(Msg, 4), PlayerController(Sender));
        }
        else if (PlayerController(Sender) != None)
        {
            PlayerController(Sender).ClientMessage("SwatAI_LLM extension is unavailable.");
        }
        return;
    }

    Super.Broadcast(Sender, Msg, Type);
}

defaultproperties
{
}


