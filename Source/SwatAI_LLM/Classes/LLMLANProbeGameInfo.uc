class LLMLANProbeGameInfo extends LLMLANChatGameInfo
    config(SwatGame);

var config bool bVIPTest, bStairDiagnostic;
var config bool bObserverTest;
var SwatGamePlayerController LabObserver;

event PostLogin(PlayerController NewPlayer)
{
    Super.PostLogin(NewPlayer);
    if (!bObserverTest || LabObserver != None || Level.NetMode != NM_DedicatedServer)
        return;

    LabObserver = SwatGamePlayerController(NewPlayer);
    if (LabObserver != None && LabObserver.SwatRepoPlayerItem != None)
    {
        LabObserver.SwatRepoPlayerItem.SetTeamID(255);
        LabObserver.ServerSetMPLoadOutSpecComplete();
        SetPlayerReady(LabObserver);
    }
}

function RestartPlayer(Controller Participant)
{
    if (bObserverTest && LabObserver != None && Participant == LabObserver)
    {
        LLMLabObserverController(LabObserver).StartLabCamera();
        log("SwatAI_LLM: lab observer stays without a pawn.");
        return;
    }
    Super.RestartPlayer(Participant);
}


function InitializeGameMode()
{
    if (bVIPTest && ServerSettings(Level.CurrentServerSettings) != None)
        ServerSettings(Level.CurrentServerSettings).GameType = MPM_VIPEscort;
    Super.InitializeGameMode();
}

defaultproperties
{
    bLANRosterProbe=true
    PlayerControllerClass=class'LLMLabObserverController'
}
