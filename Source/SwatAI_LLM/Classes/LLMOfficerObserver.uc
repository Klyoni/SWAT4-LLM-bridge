class LLMOfficerObserver extends Engine.Actor implements HTTP.ClientOwner, IInterested_GameEvent_EvidenceSecured;

import enum eClientError from HTTP.Client;

var HTTP.Client Client;
var bool bPending;
var bool bCommandActive;
var float NextSampleTime;
var Pawn FirstTarget, SecondTarget;
var SwatEnemy DiagnosticTarget;
var Actor PilotCandidate, ActiveTarget;
var SwatOfficer PilotOfficer;
var OfficerTeamInfo ActiveTeam;
var bool bResumeFallIn;
var bool bAutonomousFollow;
var OfficerTeamInfo WatchTeam;
var float WatchUntil, NextReactionTime;
var SwatEnemy WatchedThreat;
var SwatOfficer WatchOfficer;
var SwatAICharacter ReactionNPC, LastReactionNPC;
var string PilotAction;
var bool bReactionCompliant;
var name CandidateRoom, ActiveTargetName;
var string ActiveAction;
var bool bPilotRequest, bEvidenceSecured, bUnreportedOutcome;
var string RequestInvalidation;
var array<string> RecentResults;
var GameEvent_EvidenceSecured EvidenceEvent;
var bool bRestrainPilot;
var bool bDiagnosticThreat, bDiagnosticAimSet, bDiagnosticCompliant, bDiagnosticAssigned;

function BeginPlay()
{
    Super.BeginPlay();
    Client = Spawn(class'HTTP.Client');
    bRestrainPilot = InStr(Caps(Level.GetLocalURL()), "SP-FOODWALL") >= 0;
    if (bRestrainPilot && SwatGameInfo(Level.Game) != None
        && SwatGameInfo(Level.Game).GameEvents != None)
    {
        EvidenceEvent = SwatGameInfo(Level.Game).GameEvents.EvidenceSecured;
        if (EvidenceEvent != None)
            EvidenceEvent.Register(self);
    }
    if (bRestrainPilot && Level.MessageDispatcher != None)
        RegisterMessage(class'MessageCommandGiven', "CommandInterface");
    SetTimer(0.1, true);
    log("SwatAI_LLM: OfficerRedOne observation enabled.");
}

event OnMessage(Engine.Message Msg)
{
    if (MessageCommandGiven(Msg) == None)
        return;
    if (bPending && bPilotRequest)
        RequestInvalidation = "player_command";
    bResumeFallIn = false;
    bAutonomousFollow = false;
    // The command interface has already posted the player's replacement goal.
    if (WatchTeam != None && (MessageCommandGiven(Msg).Team == WatchTeam.Label
        || !WatchTeam.IsExecutingCommandGoal()))
        WatchTeam = None;
}

function bool HasPlayerCommand(SwatAIRepository Repo)
{
    return Repo.GetElementSquad().IsExecutingCommandGoal()
        || Repo.GetRedSquad().IsExecutingCommandGoal();
}

function ObserveVisibleState(OfficerRedOne Officer)
{
    local SwatEnemy Candidate, Visible;
    local OfficerCommanderAction Commander;
    local bool bThreat, bAimSet, bCompliant, bAssigned;

    foreach DynamicActors(class'SwatEnemy', Candidate)
    {
        if (class'Pawn'.static.checkConscious(Candidate) && Officer.CanSee(Candidate))
        {
            Visible = Candidate;
            break;
        }
    }

    if (Visible == None)
    {
        if (DiagnosticTarget != None)
            log("SwatAI_LLM: Reaction sample t=" $ Level.TimeSeconds $ " no visible suspect.");
        DiagnosticTarget = None;
        return;
    }

    Commander = ReadyOfficerCommander(Officer);
    bThreat = Visible.IsAThreat();
    bAimSet = Visible.AnimIsWeaponAimSet();
    bCompliant = Visible.IsCompliant();
    bAssigned = Commander != None && Commander.GetCurrentAssignment() == Visible;
    if (Visible == DiagnosticTarget && bThreat == bDiagnosticThreat && bAimSet == bDiagnosticAimSet
        && bCompliant == bDiagnosticCompliant && bAssigned == bDiagnosticAssigned)
        return;

    DiagnosticTarget = Visible;
    bDiagnosticThreat = bThreat;
    bDiagnosticAimSet = bAimSet;
    bDiagnosticCompliant = bCompliant;
    bDiagnosticAssigned = bAssigned;
    log("SwatAI_LLM: Reaction sample t=" $ Level.TimeSeconds $ " suspect=" $ Visible.Name
        $ " threat=" $ bThreat $ " aim_animation=" $ bAimSet $ " compliant=" $ bCompliant
        $ " assigned=" $ bAssigned $ " player_command=" $ bCommandActive);
}

function OfficerTeamInfo PilotTeam(SwatOfficer Officer, SwatAIRepository Repo)
{
    if (OfficerBlueOne(Officer) != None || OfficerBlueTwo(Officer) != None)
        return Repo.GetBlueSquad();
    if (OfficerRedOne(Officer) != None || OfficerRedTwo(Officer) != None)
        return Repo.GetRedSquad();
    return None;
}

function bool CanPilotAssign(OfficerTeamInfo Team, SwatAIRepository Repo, string Action)
{
    local OfficerTeamInfo Element;

    Element = Repo.GetElementSquad();
    if (Team == None || !Team.HasActiveMembers())
        return false;
    if (Element.IsExecutingCommandGoal()
        && (!Element.IsFallingIn() || (Action != "RESTRAIN" && !bAutonomousFollow)))
        return false;
    if (Action == "FOLLOW")
        return !Element.IsExecutingCommandGoal() && !Team.IsExecutingCommandGoal()
            && !Repo.GetRedSquad().IsExecutingCommandGoal() && !Repo.GetBlueSquad().IsExecutingCommandGoal();
    return !Team.IsExecutingCommandGoal() || (Action == "RESTRAIN" && Team.IsFallingIn());
}

function ResumePilotFallIn(SwatAIRepository Repo)
{
    local OfficerTeamInfo OtherTeam;
    local PlayerController PC;

    if (!bResumeFallIn || Repo.GetElementSquad().IsExecutingCommandGoal()
        || ActiveTeam.IsExecutingCommandGoal())
        return;

    OtherTeam = Repo.GetRedSquad();
    if (ActiveTeam == OtherTeam)
        OtherTeam = Repo.GetBlueSquad();
    if (OtherTeam == None || (OtherTeam.IsExecutingCommandGoal() && !OtherTeam.IsFallingIn()))
        return;

    PC = Level.GetLocalPlayerController();
    if (PC != None && PC.Pawn != None && ActiveTeam.CanExecuteCommand())
    {
        ActiveTeam.FallIn(PC.Pawn, PC.Pawn.Location);
        log("SwatAI_LLM: resumed Fall In for " $ ActiveTeam.Name);
    }
}

function bool IsPilotRoomSafe(SwatOfficer Officer)
{
    local SwatEnemy Enemy;

    if (!class'Pawn'.static.checkConscious(Officer) || Officer.GetRoomName() == '')
        return false;

    foreach DynamicActors(class'SwatEnemy', Enemy)
    {
        if (class'Pawn'.static.checkConscious(Enemy) && !Enemy.IsCompliant()
            && Enemy.IsAThreat() && Enemy.IsInRoom(Officer.GetRoomName()))
            return false;
    }
    return true;
}

function bool CanPilotInteract(SwatOfficer Officer, Actor Target, SwatAIRepository Repo)
{
    local SwatAICharacter Character;

    if (Target == None || Target.bDeleteMe || !Officer.CanSee(Target))
        return false;

    Character = SwatAICharacter(Target);
    if (Character != None)
        return (SwatEnemy(Character) != None || SwatHostage(Character) != None)
            && class'Pawn'.static.checkConscious(Character) && Character.IsCompliant()
            && !Character.IsArrested() && Character.IsInRoom(Officer.GetRoomName());

    return IEvidence(Target) != None && IEvidence(Target).CanBeUsedNow()
        && Repo.GetClosestRoomNameToPoint(Target.Location, Officer) == Officer.GetRoomName();
}

function OnEvidenceSecured(IEvidence Secured)
{
    if (ActiveTarget != None && Actor(Secured) == ActiveTarget)
        bEvidenceSecured = true;
}

function RecordResult(string Result)
{
    if (RecentResults.Length >= 12)
        RecentResults.Remove(0, 1);
    RecentResults[RecentResults.Length] = Result;
    bUnreportedOutcome = true;
    log("SwatAI_LLM: interaction outcome " $ Result);
}

function UpdatePilotOutcome(SwatAIRepository Repo)
{
    if (ActiveTargetName == '')
        return;

    if (bResumeFallIn && ActiveTeam.IsExecutingCommandGoal()
        && ActiveTarget != None && ActiveTeam.IsTeamInteractingWith(ActiveTarget))
        return;

    if (bEvidenceSecured || (SwatAICharacter(ActiveTarget) != None && SwatAICharacter(ActiveTarget).IsArrested()))
        RecordResult(ActiveAction $ ":" $ ActiveTargetName $ " completed");
    else if (Repo.GetElementSquad().IsExecutingCommandGoal()
        || (ActiveTeam.IsExecutingCommandGoal()
            && (ActiveTarget == None || !ActiveTeam.IsTeamInteractingWith(ActiveTarget))))
        RecordResult(ActiveAction $ ":" $ ActiveTargetName $ " interrupted");
    else if (ActiveTeam.IsExecutingCommandGoal())
        return;
    else
        RecordResult(ActiveAction $ ":" $ ActiveTargetName $ " incomplete");

    ResumePilotFallIn(Repo);
    bResumeFallIn = false;
    ActiveTarget = None;
    ActiveTeam = None;
    ActiveTargetName = '';
    bEvidenceSecured = false;
    NextSampleTime = Level.TimeSeconds + 2.0;
}

function SwatOfficer FindInteractionObserver(OfficerTeamInfo Team, SwatAIRepository Repo)
{
    local SwatOfficer Officer;

    if (class'Pawn'.static.checkConscious(PilotOfficer)
        && PilotOfficer.GetRoomName() == CandidateRoom
        && CanPilotInteract(PilotOfficer, PilotCandidate, Repo))
        return PilotOfficer;

    foreach DynamicActors(class'SwatOfficer', Officer)
    {
        if (PilotTeam(Officer, Repo) == Team && class'Pawn'.static.checkConscious(Officer)
            && Officer.GetRoomName() == CandidateRoom
            && CanPilotInteract(Officer, PilotCandidate, Repo))
            return Officer;
    }
    return None;
}

function RetryPilotInteraction(string Reason)
{
    NextSampleTime = Level.TimeSeconds + 1.0;
    log("SwatAI_LLM: " $ PilotAction $ " not assigned to target " $ PilotCandidate
        $ " reason=" $ Reason);
}

function ApplyPilotInteraction(string Choice)
{
    local OfficerTeamInfo Team;
    local SwatAIRepository Repo;
    local PlayerController PC;

    Repo = SwatAIRepository(Level.AIRepo);
    PC = Level.GetLocalPlayerController();
    if (Repo != None)
        Team = PilotTeam(PilotOfficer, Repo);

    if (RequestInvalidation != "")
    {
        RetryPilotInteraction(RequestInvalidation);
        return;
    }
    if (!PilotReady() || PC == None || PC.Pawn == None || Team == None || Repo.GetElementSquad() == None)
    {
        RetryPilotInteraction("not_ready");
        return;
    }
    if (!CanPilotAssign(Team, Repo, Choice))
    {
        RetryPilotInteraction("team_busy");
        return;
    }

    PilotOfficer = FindInteractionObserver(Team, Repo);
    if (PilotOfficer == None)
    {
        RetryPilotInteraction("target_unavailable_or_not_visible");
        return;
    }
    if (!IsPilotRoomSafe(PilotOfficer))
    {
        RetryPilotInteraction("room_unsafe");
        return;
    }

    bResumeFallIn = !bAutonomousFollow && Choice == "RESTRAIN"
        && (Team.IsFallingIn() || Repo.GetElementSquad().IsFallingIn());
    ActiveTeam = Team;
    ActiveAction = Choice;
    ActiveTarget = PilotCandidate;
    ActiveTargetName = PilotCandidate.Name;
    if (bAutonomousFollow && Repo.GetElementSquad().IsFallingIn())
    {
        Repo.GetElementSquad().ClearCommandGoal();
        bAutonomousFollow = false;
    }
    if (Choice == "RESTRAIN")
        ActiveTeam.Restrain(PC.Pawn, PC.Pawn.Location, SwatAICharacter(ActiveTarget));
    else
        ActiveTeam.SecureEvidence(PC.Pawn, PC.Pawn.Location, ActiveTarget);
    if (!ActiveTeam.IsTeamInteractingWith(ActiveTarget))
    {
        ActiveTarget = None;
        ActiveTargetName = '';
        ActiveTeam = None;
        bResumeFallIn = false;
        RetryPilotInteraction("stock_goal_not_accepted");
        return;
    }
    log("SwatAI_LLM: " $ Choice $ " handed " $ ActiveTargetName $ " to " $ Team.Name $ " via " $ PilotOfficer.Name);
}

function bool CanWatch(SwatOfficer Officer, SwatEnemy Threat)
{
    return class'Pawn'.static.checkConscious(Officer)
        && class'Pawn'.static.checkConscious(Threat)
        && !Threat.IsArrested() && !Threat.IsCompliant() && Threat.IsAThreat()
        && Officer.CanSee(Threat);
}

function UpdateWatch()
{
    if (WatchTeam == None)
        return;
    if (Level.TimeSeconds < WatchUntil && CanWatch(WatchOfficer, WatchedThreat)
        && WatchTeam.IsExecutingCommandGoal())
        return;

    WatchTeam.ClearCommandGoal();
    WatchTeam = None;
    WatchOfficer = None;
    WatchedThreat = None;
}

function ApplyPilotMovement(SwatAIRepository Repo)
{
    local OfficerTeamInfo Team;
    local PlayerController PC;

    if (!PilotReady() || RequestInvalidation != "" || Repo == None || Repo.GetElementSquad() == None
        || !class'Pawn'.static.checkConscious(PilotOfficer))
        return;
    Team = PilotTeam(PilotOfficer, Repo);
    PC = Level.GetLocalPlayerController();
    if (PC == None || PC.Pawn == None || !CanPilotAssign(Team, Repo, PilotAction)
        || PilotOfficer.GetRoomName() != CandidateRoom)
        return;

    if (PilotAction == "FOLLOW" && IsPilotRoomSafe(PilotOfficer))
    {
        Repo.GetElementSquad().FallIn(PC.Pawn, PC.Pawn.Location);
        bAutonomousFollow = Repo.GetElementSquad().IsFallingIn();
        if (bAutonomousFollow)
            log("SwatAI_LLM: autonomous Fall In started.");
    }
    else if (PilotAction == "WATCH" && CanWatch(PilotOfficer, SwatEnemy(PilotCandidate)))
    {
        if (bAutonomousFollow && Repo.GetElementSquad().IsFallingIn())
        {
            Repo.GetElementSquad().ClearCommandGoal();
            bAutonomousFollow = false;
        }
        Team.Cover(PC.Pawn, PilotOfficer.Location, PilotCandidate.Location);
        if (!Team.IsExecutingCommandGoal())
            return;
        WatchTeam = Team;
        WatchOfficer = PilotOfficer;
        WatchedThreat = SwatEnemy(PilotCandidate);
        WatchUntil = Level.TimeSeconds + 4.0;
        log("SwatAI_LLM: short stock Cover via " $ PilotOfficer.Name $ " toward " $ PilotCandidate.Name);
    }
}

function bool SampleNPCReaction()
{
    local SwatAICharacter NPC, Fallback;
    local PlayerController PC;
    local HTTP.Message Message;

    if (Level.TimeSeconds < NextReactionTime)
        return false;
    PC = Level.GetLocalPlayerController();
    if (PC == None || PC.Pawn == None)
        return false;

    foreach DynamicActors(class'SwatAICharacter', NPC)
    {
        if (!CanReact(NPC, PC.Pawn))
            continue;
        Fallback = NPC;
        if (NPC != LastReactionNPC)
            break;
    }
    NPC = Fallback;
    if (NPC == None)
        return false;

    Message = Spawn(class'HTTP.Message');
    if (Message == None)
        return false;
    ReactionNPC = NPC;
    LastReactionNPC = NPC;
    bReactionCompliant = NPC.IsCompliant();
    NextReactionTime = Level.TimeSeconds + 15.0;
    bPending = true;
    Message.AddQueryString("action", "REACT");
    if (SwatHostage(NPC) != None)
        Message.AddQueryString("role", "CIVILIAN");
    else
        Message.AddQueryString("role", "SUSPECT");
    if (bReactionCompliant)
        Message.AddQueryString("compliant", "1");
    Message.AddQueryString("distance", string(int(VSize(NPC.Location - PC.Pawn.Location))));
    log("SwatAI_LLM: reaction requested for " $ NPC.Name);
    Client.Send(Message, "http://127.0.0.1:8000/swat-restrain-pilot", 'POST', self, 1, false, true);
    return true;
}

function bool CanReact(SwatAICharacter NPC, Pawn PlayerPawn)
{
    return (SwatEnemy(NPC) != None || SwatHostage(NPC) != None)
        && class'Pawn'.static.checkConscious(NPC) && !NPC.IsArrested()
        && NPC.GetRoomName() != '' && PlayerPawn.IsInRoom(NPC.GetRoomName()) && NPC.CanSee(PlayerPawn);
}

function ApplyPilotReaction(string Choice)
{
    local PlayerController PC;
    local HostageSpeechManagerAction CivilianSpeech;
    local EnemySpeechManagerAction SuspectSpeech;

    PC = Level.GetLocalPlayerController();
    if (Choice == "WAIT" || PC == None || PC.Pawn == None || !CanReact(ReactionNPC, PC.Pawn)
        || ReactionNPC.IsCompliant() != bReactionCompliant)
        return;

    if (SwatHostage(ReactionNPC) != None)
    {
        CivilianSpeech = SwatHostage(ReactionNPC).GetHostageSpeechManagerAction();
        if (CivilianSpeech == None)
            return;
        if (Choice == "CALL_HELP")
            CivilianSpeech.TriggerInDangerSpeech();
        else if (Choice == "ANSWER")
            CivilianSpeech.TriggerSpottedOfficerNormalSpeech();
        else
            return;
    }
    else
    {
        SuspectSpeech = SwatEnemy(ReactionNPC).GetEnemySpeechManagerAction();
        if (SuspectSpeech == None || Choice != "ANSWER" || bReactionCompliant
            || SwatEnemy(ReactionNPC).GetEnemyCommanderAction() == None)
            return;
        SuspectSpeech.TriggerOfficerEncounteredSpeech();
    }
    log("SwatAI_LLM: NPC reaction " $ Choice $ " via " $ ReactionNPC.Name);
}

function SamplePilot(SwatAIRepository Repo)
{
    local Actor Target, Evidence;
    local SwatAICharacter Character;
    local SwatEnemy Threat, BestThreat;
    local SwatOfficer Officer, Observer, ThreatObserver, FollowObserver;
    local PlayerController PC;
    local OfficerTeamInfo Team;
    local IEvidence CandidateEvidence;
    local HTTP.Message Message;
    local string Action, History;
    local float Distance, BestDistance, ThreatDistance;
    local int i;

    UpdateWatch();
    UpdatePilotOutcome(Repo);
    if (bPending)
    {
        if (RequestInvalidation == "" && PilotCandidate != None
            && (PilotAction == "RESTRAIN" || PilotAction == "SECURE_EVIDENCE"))
        {
            Team = PilotTeam(PilotOfficer, Repo);
            if (!CanPilotAssign(Team, Repo, PilotAction))
                RequestInvalidation = "team_busy";
            else
            {
                Observer = FindInteractionObserver(Team, Repo);
                if (Observer != None && !IsPilotRoomSafe(Observer))
                    RequestInvalidation = "room_unsafe";
                else if (SwatAICharacter(PilotCandidate) != None
                    && (!SwatAICharacter(PilotCandidate).IsCompliant()
                        || SwatAICharacter(PilotCandidate).IsArrested()))
                    RequestInvalidation = "target_state_changed";
            }
        }
        return;
    }

    if (Client == None || ActiveTargetName != '' || WatchTeam != None || Level.TimeSeconds < NextSampleTime)
        return;
    if (SampleNPCReaction())
        return;
    PC = Level.GetLocalPlayerController();

    foreach DynamicActors(class'SwatOfficer', Officer)
    {
        Team = PilotTeam(Officer, Repo);
        if (CanPilotAssign(Team, Repo, "WATCH"))
        {
            foreach DynamicActors(class'SwatEnemy', Threat)
            {
                if (!CanWatch(Officer, Threat))
                    continue;
                Distance = VSize(Threat.Location - Officer.Location);
                if (BestThreat == None || Distance < ThreatDistance)
                {
                    BestThreat = Threat;
                    ThreatObserver = Officer;
                    ThreatDistance = Distance;
                }
            }
        }

        if (FollowObserver == None && PC != None && PC.Pawn != None
            && CanPilotAssign(Team, Repo, "FOLLOW") && IsPilotRoomSafe(Officer)
            && VSize(PC.Pawn.Location - Officer.Location) > 250.0)
            FollowObserver = Officer;

        if (!CanPilotAssign(Team, Repo, "RESTRAIN") || !IsPilotRoomSafe(Officer))
            continue;

        foreach DynamicActors(class'SwatAICharacter', Character)
        {
            if (!CanPilotInteract(Officer, Character, Repo))
                continue;
            Distance = VSize(Character.Location - Officer.Location);
            if (Action != "RESTRAIN" || Distance < BestDistance)
            {
                Target = Character;
                Observer = Officer;
                BestDistance = Distance;
                Action = "RESTRAIN";
            }
        }

        if (Action == "RESTRAIN" || !CanPilotAssign(Team, Repo, "SECURE_EVIDENCE"))
            continue;

        foreach DynamicActors(class'IEvidence', CandidateEvidence)
        {
            Evidence = Actor(CandidateEvidence);
            if (!CanPilotInteract(Officer, Evidence, Repo))
                continue;
            Distance = VSize(Evidence.Location - Officer.Location);
            if (Target == None || Distance < BestDistance)
            {
                Target = Evidence;
                Observer = Officer;
                BestDistance = Distance;
                Action = "SECURE_EVIDENCE";
            }
        }
    }

    if (BestThreat != None)
    {
        Action = "WATCH";
        Target = BestThreat;
        Observer = ThreatObserver;
        BestDistance = ThreatDistance;
    }
    else if (Target == None && FollowObserver != None)
    {
        Action = "FOLLOW";
        Observer = FollowObserver;
        BestDistance = VSize(PC.Pawn.Location - Observer.Location);
    }
    else if (Target == None)
    {
        if (!bUnreportedOutcome)
            return;
        Action = "WAIT";
    }

    Message = Spawn(class'HTTP.Message');
    if (Message == None)
        return;

    for (i = 0; i < RecentResults.Length; ++i)
    {
        if (i > 0)
            History = History $ ",";
        History = History $ RecentResults[i];
    }
    Message.AddQueryString("recent_results", History);
    Message.AddQueryString("action", Action);
    if (Observer != None)
    {
        Team = PilotTeam(Observer, Repo);
        if (Action == "RESTRAIN" && (Team.IsFallingIn() || Repo.GetElementSquad().IsFallingIn()))
            Message.AddQueryString("following", "1");
        Message.AddQueryString("distance", string(int(BestDistance)));
    }
    PilotAction = Action;
    PilotCandidate = Target;
    PilotOfficer = Observer;
    if (Observer != None)
        CandidateRoom = Observer.GetRoomName();
    RequestInvalidation = "";
    bPilotRequest = true;
    bPending = true;
    NextSampleTime = Level.TimeSeconds + 5.0;
    log("SwatAI_LLM: pilot snapshot action=" $ Action $ " officer=" $ Observer $ " target=" $ Target $ " history=" $ History);
    Client.Send(Message, "http://127.0.0.1:8000/swat-restrain-pilot", 'POST', self, 1, false, true);
}

function OfficerCommanderAction ReadyOfficerCommander(SwatOfficer Officer)
{
    local AI_Resource Resource;
    local AI_Goal Goal;

    Resource = AI_Resource(Officer.CharacterAI);
    if (Resource == None)
        return None;
    Goal = Resource.FindGoalByName("Commander");
    if (Goal == None)
        return None;
    return OfficerCommanderAction(Goal.AchievingAction);
}

function bool PilotReady()
{
    local SwatOfficer Officer;
    local PlayerController PC;
    local bool bOfficerReady;

    PC = Level.GetLocalPlayerController();
    if (PC == None || PC.Pawn == None)
        return false;

    foreach DynamicActors(class'SwatOfficer', Officer)
    {
        if (!class'Pawn'.static.checkConscious(Officer))
            continue;
        if (ReadyOfficerCommander(Officer) == None)
            return false;
        bOfficerReady = true;
    }
    return bOfficerReady;
}

function Timer()
{
    local OfficerRedOne Officer;
    local SwatEnemy Candidate;
    local Pawn First, Second;
    local SwatAIRepository Repo;
    local HTTP.Message Message;
    local bool bActive;

    Repo = SwatAIRepository(Level.AIRepo);
    if (Repo == None || Repo.GetElementSquad() == None || Repo.GetRedSquad() == None)
        return;

    bActive = HasPlayerCommand(Repo);
    if (bActive != bCommandActive)
    {
        bCommandActive = bActive;
        log("SwatAI_LLM: OfficerRedOne player command active=" $ bActive
            $ " element_fall_in=" $ Repo.GetElementSquad().IsFallingIn()
            $ " red_fall_in=" $ Repo.GetRedSquad().IsFallingIn());
    }
    foreach DynamicActors(class'OfficerRedOne', Officer)
        break;
    if (class'Pawn'.static.checkConscious(Officer))
        ObserveVisibleState(Officer);
    else
        DiagnosticTarget = None;
    if (bRestrainPilot)
    {
        if (PilotReady())
            SamplePilot(Repo);
        return;
    }
    if (Client == None || bPending || bActive || Level.TimeSeconds < NextSampleTime)
        return;

    foreach DynamicActors(class'SwatEnemy', Candidate)
    {
        if (!class'Pawn'.static.checkConscious(Candidate) || (!Candidate.IsAThreat() && !Candidate.IsCompliant())
            || !Officer.CanSee(Candidate))
            continue;
        if (First == None)
            First = Candidate;
        else
        {
            Second = Candidate;
            break;
        }
    }

    if (First == None)
    {
        FirstTarget = None;
        SecondTarget = None;
        return;
    }

    if (First == FirstTarget && Second == SecondTarget)
        return;

    Message = Spawn(class'HTTP.Message');
    if (Message == None)
        return;

    FirstTarget = First;
    SecondTarget = Second;
    bPending = true;
    NextSampleTime = Level.TimeSeconds + 5.0;
    Message.AddQueryString("first", string(int(VSize(First.Location - Officer.Location))));
    log("SwatAI_LLM: OfficerRedOne observed candidate " $ First.Name);
    if (Second != None)
    {
        Message.AddQueryString("second", string(int(VSize(Second.Location - Officer.Location))));
        log("SwatAI_LLM: OfficerRedOne observed second candidate " $ Second.Name);
    }
    Client.Send(Message, "http://127.0.0.1:8000/swat-officer-observe", 'POST', self, 1, false, true);
}

function OnRequestSuccess(int StatusCode, string Response, string Hostname, int Port)
{
    bPending = false;
    if (ReactionNPC != None)
    {
        if (StatusCode == 200)
            ApplyPilotReaction(Response);
        ReactionNPC = None;
        return;
    }
    if (bPilotRequest)
    {
        bPilotRequest = false;
        log("SwatAI_LLM: interaction response HTTP " $ StatusCode $ " choice=" $ Response);
        if (StatusCode == 200)
        {
            bUnreportedOutcome = false;
            if (RequestInvalidation == "" && Response == PilotAction
                && (Response == "FOLLOW" || Response == "WATCH"))
                ApplyPilotMovement(SwatAIRepository(Level.AIRepo));
            else if (Response == PilotAction && PilotCandidate != None)
            {
                if ((Response == "RESTRAIN" && SwatAICharacter(PilotCandidate) != None)
                    || (Response == "SECURE_EVIDENCE" && IEvidence(PilotCandidate) != None))
                    ApplyPilotInteraction(Response);
            }
        }
        PilotCandidate = None;
        PilotOfficer = None;
        return;
    }
    if (StatusCode == 200 && (Response == "FIRST" || (Response == "SECOND" && SecondTarget != None) || Response == "DEFAULT"))
        log("SwatAI_LLM: OfficerRedOne Gemma choice=" $ Response $ ", player command active=" $ bCommandActive);
    else
    {
        FirstTarget = None;
        SecondTarget = None;
        log("SwatAI_LLM: OfficerRedOne observation rejected, HTTP " $ StatusCode);
    }
}

function OnRequestFailure(eClientError ErrorCode, string ErrorMessage, string Hostname, int Port)
{
    bPending = false;
    bPilotRequest = false;
    ReactionNPC = None;
    PilotCandidate = None;
    PilotOfficer = None;
    FirstTarget = None;
    SecondTarget = None;
    log("SwatAI_LLM: OfficerRedOne observation failed: " $ ErrorMessage);
}

event Destroyed()
{
    if (EvidenceEvent != None)
        EvidenceEvent.UnRegister(self);
    if (Client != None)
        Client.Destroy();
    Super.Destroyed();
}
