class LLMLANChatProbe extends Engine.Actor implements HTTP.ClientOwner;

import enum eClientError from HTTP.Client;
import enum EquipmentSlot from Engine.HandheldEquipment;
import enum EAnimPlayType from Engine.Pawn;
import enum Pocket from Engine.HandheldEquipment;

var SwatGamePlayerController Bot;
var string LoadoutSelection;
var bool bLoadoutFallback;
var int SpawnInventoryCount;
var string EquipmentChoice;
var int RequestedSlot;
var bool bEquipCheckPending;
var float EquipDeadline;
var byte OfferedOptiwand[2];
var bool bInspectAtDestination, bOptiwandEquipPending;
var rotator OptiwandHeading;
var Actor ScanTarget, OfferedScanTarget;
var string ScanMode, OfferedScanMode;
var bool bScanAnimating;
var float ScanSampleTime;
var string LastOptiwandObservation;
var int OptiwandVisibleCount;
var HTTP.Client Client;
var Controller Requester;
var bool bSpawnSnapshotPending, bMovementReportPending;
var Pawn MovePawn;
var vector MoveStart, MoveDestination, ZoneExit;
var SwatDoor ZoneDoor;
var bool bDoorTest, bLockedDoorTest;
var string ZoneAction, ZoneFrom, ZoneTarget, ZoneObserved, ZoneReason;
var bool bZoneMoving, bZoneLeft, bZoneCrossing;
var float ZoneStarted;
var bool bUnlockOffered, bUnlockPending, bUnlockRequested;
var bool bOpenOffered, bOpenPending;
var NetPlayer SeenVIP;
var NetPlayer OfferedOpponent;
var bool bThrowPending, bThrowStarted, bThrowAtVIP;
var string VIPToolPending;
var VIPGoalBase OfferedExtraction;
var string StairTarget;
var vector StairGoal;
var bool bStairMoving;
var VIPGoalBase NavigationExtraction;
var bool bExtractionPending;
var string VIPAction;
var bool bVIPPending, bVIPRequested;
var bool bApproachOffered, bApproachOnly;
var array<SwatDoor> AlternateDoors;
var string BlockedZoneDoorNames[16];
var int BlockedZoneDoorCount;
var array<vector> MoveOptions;
var float MoveDeadline, LastMoveProgress;
var NavigationPoint MoveAnchor;
var bool bMovingToAnchor;
var bool bSnapshotScheduled;
var Pawn RoundPawn;
var string SWATSpawnZone;
var int DecisionNumber;
var string RecentMovement;
var bool bAvoidBlockedDestination;
var SwatDoor LastCollisionDoor;
var vector LastDoorCollisionPosition;
var vector BlockedDestination;
var bool bNamedRoomSnapshot;
var int VisiblePawnCount, KnownRoomLinks;
var string KnownTopology;
var array<string> TeamMessages;
var bool bUnreportedScan, bHasPreviousMove;
var vector PreviousMoveOrigin;
var bool bTopologySampled;
var LLMLANRouteObstacle RouteObstacle;


function BeginPlay()
{
    Super.BeginPlay();
    Client = Spawn(class'HTTP.Client');
    Disable('Tick');
}

function bool IsTeammate(Controller Sender)
{
    return Sender != None && Sender != Bot && Sender.PlayerReplicationInfo != None
        && Bot != None && Bot.PlayerReplicationInfo != None
        && Bot.PlayerReplicationInfo.Team != None
        && Sender.PlayerReplicationInfo.Team == Bot.PlayerReplicationInfo.Team;
}

function RememberTeamMessage(Controller Sender, string Message)
{
    if (!IsTeammate(Sender) || Message == "")
        return;
    if (TeamMessages.Length == 6)
        TeamMessages.Remove(0, 1);
    TeamMessages[TeamMessages.Length] = Sender.PlayerReplicationInfo.PlayerName $ ": " $ Left(Message, 140);
}

function RequestAck(Controller Sender)
{
    local HTTP.Message Message;

    if (bSpawnSnapshotPending || bMovementReportPending || MovePawn != None || Requester != None || Client == None || !IsTeammate(Sender))
        return;
    Message = Spawn(class'HTTP.Message');
    if (Message == None)
        return;

    Requester = Sender;
    Message.AddQueryString("prompt", "A teammate sent the synthetic message LAN team test. Reply with exactly ACK.");
    Message.AddQueryString("context", "You are " $ Bot.PlayerReplicationInfo.PlayerName $ ", a virtual teammate in a local SWAT 4 chat test.");
    log("SwatAI_LLM: LAN TeamSay probe sent to Gemma.");
    Client.Send(Message, "http://127.0.0.1:8000/swat-command", 'POST', self, 1, false, true);
}

function bool IsSupported(Pawn Subject, vector Position)
{
    local vector HitLocation, HitNormal;

    if (Subject.Trace(HitLocation, HitNormal,
        Position - (vect(0,0,1) * (Subject.CollisionHeight + 16.0)), Position, false) != None
        && HitNormal.Z >= 0.7)
        return true;

    return Subject.IsLocationReachable(Position);
}

function vector ProjectToSpawnHeight(vector Position)
{
    Position.Z = MoveStart.Z;
    return Position;
}

function bool IsRouteClear(vector Start, vector End)
{
    local vector Segment, Nearest, Offset;
    local float LengthSquared, Fraction;

    if (RouteObstacle == None)
        return true;

    Segment = End - Start;
    Segment.Z = 0;
    Offset = RouteObstacle.Location - Start;
    Offset.Z = 0;
    LengthSquared = Segment Dot Segment;
    if (LengthSquared < 1.0)
        return true;
    Fraction = FClamp((Offset Dot Segment) / LengthSquared, 0.0, 1.0);
    Nearest = Offset - Segment * Fraction;
    return VSize(Nearest) >= RouteObstacle.CollisionRadius + MovePawn.CollisionRadius - 1.0;
}

function bool IsAllowedDestination(vector Point)
{
    return !bAvoidBlockedDestination || VSize(Point - BlockedDestination) > 24.0;
}

function FindGraphMoveOptions()
{
    local NavigationPoint Node, Destination;
    local ReachSpec Link;
    local vector Point, AnchorPoint;
    local float Distance, AnchorDistance;
    local int i;

    MoveAnchor = None;
    AnchorDistance = 320.0;
    for (Node = Level.NavigationPointList; Node != None; Node = Node.NextNavigationPoint)
    {
        Point = ProjectToSpawnHeight(Node.Location);
        Distance = VSize(Point - MoveStart);
        if (Distance >= AnchorDistance || Node.bBlocked || Abs(Node.Location.Z - MoveStart.Z) > 40.0
            || !IsRouteClear(MoveStart, Point) || !MovePawn.FastTrace(Point, MoveStart) || !IsSupported(MovePawn, Point)
            || !MovePawn.CanSetLocation(Point))
            continue;
        MoveAnchor = Node;
        AnchorPoint = Point;
        AnchorDistance = Distance;
    }
    if (MoveAnchor == None)
        return;

    for (i = 0; i < MoveAnchor.PathList.Length && MoveOptions.Length < 2; ++i)
    {
        Link = MoveAnchor.PathList[i];
        if (Link == None || Link.End == None || Link.bPruned != 0 || Link.Distance > 320
            || Link.Distance <= 0 || Link.CollisionRadius < int(MovePawn.CollisionRadius)
            || Link.CollisionHeight < int(MovePawn.CollisionHeight))
            continue;

        Destination = Link.End;
        Point = ProjectToSpawnHeight(Destination.Location);
        if (Destination.bBlocked || Abs(Destination.Location.Z - MoveStart.Z) > 40.0
            || !IsAllowedDestination(Point) || VSize(Point - MoveStart) < 32.0 || !IsSupported(MovePawn, Point)
            || !IsRouteClear(AnchorPoint, Point) || !MovePawn.FastTrace(Point, AnchorPoint) || !MovePawn.CanSetLocation(Point))
            continue;
        if (MoveOptions.Length == 0 || VSize(Point - MoveOptions[0]) > 16.0)
            MoveOptions[MoveOptions.Length] = Point;
    }
    if (MoveOptions.Length == 0)
        MoveAnchor = None;
}

function FindMoveOptions()
{
    local vector Axes[4], Candidate;
    local int i, Pass;

    Axes[0] = vect(1,0,0);
    Axes[1] = vect(0,1,0);
    Axes[2] = vect(-1,0,0);
    Axes[3] = vect(0,-1,0);
    MoveOptions.Length = 0;
    FindGraphMoveOptions();
    for (Pass = 0; Pass < 2 && MoveOptions.Length == 0; ++Pass)
    {
        for (i = 0; i < 4 && MoveOptions.Length < 2; ++i)
        {
            Candidate = MoveStart + Axes[i] * (70.0 - 22.0 * Pass);
            if (IsAllowedDestination(Candidate) && IsRouteClear(MoveStart, Candidate) && MovePawn.FastTrace(Candidate, MoveStart)
                && IsSupported(MovePawn, Candidate)
                && MovePawn.CanSetLocation(Candidate))
                MoveOptions[MoveOptions.Length] = Candidate;
        }
    }
}

function RequestSpawnSnapshot()
{
    if (Bot == None || Bot.Pawn == None || Bot.Pawn == RoundPawn)
        return;

    if (RouteObstacle != None)
        RouteObstacle.Destroy();
    RouteObstacle = None;
    RoundPawn = Bot.Pawn;
    if (Bot.PlayerReplicationInfo.Team.TeamIndex == 0)
        SWATSpawnZone = ResolveLandmarkZone(RoundPawn, RoundPawn);
    DecisionNumber = 0;
    bUnreportedScan = false;
    bHasPreviousMove = false;
    TeamMessages.Length = 0;
    RecentMovement = "";
    LastOptiwandObservation = "";
    LastCollisionDoor = None;
    bAvoidBlockedDestination = false;
    ScheduleDecision(0.9);
}

function ScheduleDecision(float Delay)
{
    if (Level.Game.bGameEnded || bSnapshotScheduled || bSpawnSnapshotPending
        || bMovementReportPending || MovePawn != None || Bot == None || Bot.Pawn != RoundPawn
        || !class'Pawn'.static.checkConscious(RoundPawn))
        return;
    bSnapshotScheduled = true;
    SetTimer(Delay, false);
}

function string ResolveLandmarkZone(Actor Landmark, Pawn Viewer)
{
    local NavigationPoint Node;
    local SwatDoor Door;
    local float Distance, Best;
    local string Label, Result;

    Best = 440.0;
    for (Node = Level.NavigationPointList; Node != None; Node = Node.NextNavigationPoint)
    {
        Distance = VSize(Node.Location - Landmark.Location);
        if (Distance >= Best || Abs(Node.Location.Z - Landmark.Location.Z) > 56.0
            || !Viewer.FastTrace(Node.Location, Landmark.Location))
            continue;
        Label = Node.GetPropertyText("RoomName");
        if (Label == "" || Label ~= "None" || Label == (Chr(34) $ Chr(34)))
            continue;
        Best = Distance;
        Result = Label;
    }

    if (Result == "")
        foreach AllActors(class'SwatDoor', Door)
        {
            Distance = VSize(Door.Location - Landmark.Location);
            if (Distance >= Best || Abs(Door.Location.Z - Landmark.Location.Z) > 96.0
                || !Viewer.FastTrace(Door.Location + Normal(Landmark.Location - Door.Location) * 24.0, Landmark.Location))
                continue;
            if (Door.ActorIsToMyLeft(Landmark))
                Label = Door.LeftRoomName;
            else
                Label = Door.RightRoomName;
            if (Label == "")
                continue;
            Best = Distance;
            Result = Label;
        }
    if (Result != "")
        return ZoneID(Result);
    return "";
}

function string BuildVIPLandmarks()
{
    local VIPGoalBase Goal;
    local LLMGameInfo Game;
    local LLMLANChatProbe Probe;
    local int I;
    local string Zone, Result, Starts;

    OfferedExtraction = None;
    NavigationExtraction = None;
    Game = LLMGameInfo(Level.Game);
    if (Game == None || GameModeVIP(Game.GetGameMode()) == None)
        return "";

    foreach AllActors(class'VIPGoalBase', Goal)
    {
        if (Bot.PlayerReplicationInfo.Team.TeamIndex == 0
            && (NavigationExtraction == None
                || VSize(Goal.Location - MovePawn.Location) < VSize(NavigationExtraction.Location - MovePawn.Location)))
            NavigationExtraction = Goal;
        Zone = ResolveLandmarkZone(Goal, MovePawn);
        if (OfferedExtraction == None && NetPlayer(MovePawn) != None
            && NetPlayer(MovePawn).IsTheVIP() && !NetPlayer(MovePawn).IsArrested()
            && IsAtExtractionArea(Goal, Zone))
            OfferedExtraction = Goal;
        if (Zone != "")
            Result = Result $ " VIP extraction marker near graph zone " $ Zone $ ".";
        else
            Result = Result $ " VIP extraction marker has no mapped zone.";
        if (Bot.PlayerReplicationInfo.Team.TeamIndex == 0)
            Result = Result $ " Extraction offset in map coordinates: " $ (Goal.Location - MovePawn.Location) $ ".";
    }
    for (I = 0; I < Game.LANChatProbes.Length; ++I)
    {
        Probe = Game.LANChatProbes[I];
        if (Probe == None || Probe.SWATSpawnZone == "" || Probe.Bot == None
            || Probe.RoundPawn == None || Probe.Bot.Pawn != Probe.RoundPawn
            || InStr(Starts, "[" $ Probe.SWATSpawnZone $ "]") >= 0)
            continue;
        Starts = Starts $ "[" $ Probe.SWATSpawnZone $ "] ";
    }
    if (Starts != "")
        Result = Result $ " SWAT starting zones near " $ Starts $ ".";
    return Result;
}

function bool IsAtExtractionArea(VIPGoalBase Goal, string GoalZone)
{
    if (GoalZone != "")
        return ResolveLandmarkZone(MovePawn, MovePawn) == GoalZone
            && (MovePawn.IsLocationReachable(Goal.Location) || FindExtractionStep(Goal.Location) != None);

    // Unnamed outdoor areas use proximity and direct reachability.
    return VSize(Goal.Location - MovePawn.Location) <= 240.0
        && MovePawn.IsLocationReachable(Goal.Location);
}

function string DescribeExtractionProgress(vector Point)
{
    local float Change;
    local vector Goal;

    if (NavigationExtraction == None)
        return "";
    Goal = NavigationExtraction.Location;
    Change = VSize((Goal - MoveStart) * vect(1,1,0)) - VSize((Goal - Point) * vect(1,1,0));
    if (Change >= 12.0)
        return " This step is " $ int(Change) $ " units closer to extraction horizontally.";
    if (Change <= -12.0)
        return " This step is " $ int(-Change) $ " units farther from extraction horizontally.";
    return " This step barely changes horizontal distance to extraction.";
}

function string DescribeMoveOption(vector Point)
{
    local NavigationPoint Node;
    local float Best, Distance;
    local string Label, Zone;

    Best = 150.0;
    for (Node = Level.NavigationPointList; Node != None; Node = Node.NextNavigationPoint)
    {
        Distance = VSize(Node.Location - Point);
        if (Distance >= Best || Abs(Node.Location.Z - Point.Z) > 40.0)
            continue;
        Label = Node.GetPropertyText("RoomName");
        if (Label == "" || Label ~= "None" || Label == (Chr(34) $ Chr(34))
            || !MovePawn.FastTrace(Node.Location, Point))
            continue;
        Best = Distance;
        Zone = ZoneID(Label);
    }
    if (Zone == "")
        return " Local waypoint with no confirmed room label.";
    return " Local waypoint near " $ Zone $ ".";
}

function string ReadNearbyRoomLabel()
{
    local NavigationPoint Node;
    local float Distance, BestDistance;
    local string Label, BestLabel;

    BestDistance = 360.0;
    for (Node = Level.NavigationPointList; Node != None; Node = Node.NextNavigationPoint)
    {
        Distance = VSize(Node.Location - MovePawn.Location);
        if (Distance >= BestDistance || Abs(Node.Location.Z - MovePawn.Location.Z) > 56.0
            || !MovePawn.FastTrace(Node.Location, MovePawn.Location))
            continue;
        Label = Node.GetPropertyText("RoomName");
        if (Label == "" || Label ~= "None" || Label == (Chr(34) $ Chr(34)))
            continue;
        BestLabel = Label;
        BestDistance = Distance;
    }
    return BestLabel;
}

function string ReadNearbyDoorSide()
{
    local SwatDoor Door;
    local vector Offset, NearSide;
    local float Distance, BestDistance;
    local string Label, BestLabel;

    BestDistance = 440.0;
    foreach AllActors(class'SwatDoor', Door)
    {
        Offset = MovePawn.Location - Door.Location;
        Distance = VSize(Offset);
        if (Distance >= BestDistance || Abs(Offset.Z) > 96.0)
            continue;
        NearSide = Door.Location + Normal(Offset) * 24.0;
        if (!MovePawn.FastTrace(NearSide, MovePawn.Location))
            continue;

        if (Door.ActorIsToMyLeft(MovePawn))
            Label = Door.LeftRoomName;
        else
            Label = Door.RightRoomName;
        if (Label != "")
        {
            BestLabel = Label;
            BestDistance = Distance;
        }
    }
    return BestLabel;
}

function string ReadKnownTopology()
{
    local SwatDoor Door;
    local string Edge, Reverse, Edges, Reason;
    local int DoorCount, SkippedCount;

    if (!bTopologySampled)
    {
        bTopologySampled = true;
        foreach AllActors(class'SwatDoor', Door)
        {
            ++DoorCount;
            Reason = "";
            if (Door.LeftRoomName == "")
                Reason = "empty_left";
            else if (Door.RightRoomName == "")
                Reason = "empty_right";
            else if (Door.LeftRoomName ~= Door.RightRoomName)
                Reason = "same_room";
            if (Reason != "")
            {
                ++SkippedCount;
                log("SwatAI_LLM: topology skipped door " $ Door.Name
                    $ " left='" $ Door.LeftRoomName $ "' right='" $ Door.RightRoomName
                    $ "' at " $ Door.Location $ " reason=" $ Reason);
                continue;
            }
            Edge = Door.LeftRoomName $ " / " $ Door.RightRoomName;
            Reverse = Door.RightRoomName $ " / " $ Door.LeftRoomName;
            if (InStr(Edges, "[" $ Edge $ "]") >= 0 || InStr(Edges, "[" $ Reverse $ "]") >= 0)
                continue;
            Edges = Edges $ "[" $ Edge $ "] ";
            ++KnownRoomLinks;
        }
        if (IsFoodwall())
        {
            Edges = Edges $ "[HallwayLevel2 / Stairwell] ";
            ++KnownRoomLinks;
            // The floor plan shows a second staircase outside the back entrance.
            // Its landmark name and connections are inferred until confirmed in MP.
            Edges = Edges $ "[Alleyway / RearLanding] [RearLanding / HallwayLevel2] ";
            KnownRoomLinks += 2;
        }
        if (KnownRoomLinks > 0)
            KnownTopology = " Known map connections: " $ Edges $ ".";
        log("SwatAI_LLM: topology doors=" $ DoorCount $ " edges=" $ KnownRoomLinks
            $ " skipped=" $ SkippedCount);
    }
    return KnownTopology;
}

function string BuildLocalObservations()
{
    local Controller Other;
    local Pawn Seen;
    local vector Offset;
    local string Result, Side, NearbyLabel;
    local name Room;

    SeenVIP = None;
    OfferedOpponent = None;
    bNamedRoomSnapshot = false;
    VisiblePawnCount = 0;

    if (Level.AIRepo != None)
    {
        Room = MovePawn.GetRoomName();
        if (Room != '')
        {
            bNamedRoomSnapshot = true;
            Result = " Current room: " $ string(Room) $ ".";
        }
    }

    if (!bNamedRoomSnapshot)
    {
        NearbyLabel = ReadNearbyRoomLabel();
        if (NearbyLabel == "")
            NearbyLabel = ReadNearbyDoorSide();
        if (NearbyLabel != "")
        {
            bNamedRoomSnapshot = true;
            Result = " Nearby mapped area: " $ NearbyLabel $ ".";
        }
    }

    for (Other = Level.ControllerList; Other != None && VisiblePawnCount < 5; Other = Other.NextController)
    {
        Seen = Other.Pawn;
        if (Seen == MovePawn || !class'Pawn'.static.checkConscious(Seen))
            continue;
        Offset = Seen.Location - MovePawn.Location;
        if (VSize(Offset) > 900.0 || (Normal(Offset) Dot Vector(MovePawn.Rotation)) < 0.5
            || !MovePawn.LineOfSightTo(Seen))
            continue;

        Side = "other";
        if (OfferedOpponent == None && NetPlayer(Seen) != None && !NetPlayer(Seen).IsTheVIP()
            && Other.PlayerReplicationInfo != None && Other.PlayerReplicationInfo.Team != None
            && !IsTeammate(Other))
            OfferedOpponent = NetPlayer(Seen);
        if (IsTeammate(Other))
            Side = "teammate";
        if (NetPlayer(Seen) != None && NetPlayer(Seen).IsTheVIP())
        {
            SeenVIP = NetPlayer(Seen);
            Result = Result $ " Visible VIP (" $ Side $ ").";
            if (SeenVIP.IsArrested())
                Result = Result $ " VIP is in cuffs.";
        }
        Result = Result $ " Visible " $ Side $ " at relative offset " $ Offset $ ".";
        if (Level.AIRepo != None && Side == "other" && Seen.GetRoomName() != '')
            Result = Result $ " Visible other character in room " $ ZoneID(string(Seen.GetRoomName())) $ ".";
        ++VisiblePawnCount;
    }
    if (VisiblePawnCount == 0)
        Result = Result $ " No character visible in the sampled field of view.";
    return Result;
}

function VerifySpawnLoadout()
{
    local DynamicLoadOutSpec Spec;

    SpawnInventoryCount = 0;
    if (NetPlayer(RoundPawn) == None)
        return;
    Spec = NetPlayer(RoundPawn).GetLoadOutSpec();
    if (Spec == None)
        return;
    if (Spec.LoadOutSpec[Pocket.Pocket_PrimaryWeapon] != None && Spec.LoadOutSpec[Pocket.Pocket_PrimaryAmmo] != None)
        ++SpawnInventoryCount;
    if (Spec.LoadOutSpec[Pocket.Pocket_SecondaryWeapon] != None && Spec.LoadOutSpec[Pocket.Pocket_SecondaryAmmo] != None)
        ++SpawnInventoryCount;
    if (Spec.LoadOutSpec[Pocket.Pocket_EquipOne] != None)
        ++SpawnInventoryCount;
    if (Spec.LoadOutSpec[Pocket.Pocket_EquipTwo] != None)
        ++SpawnInventoryCount;
    if (Spec.LoadOutSpec[Pocket.Pocket_BodyArmor] != None)
        ++SpawnInventoryCount;
    if (Spec.LoadOutSpec[Pocket.Pocket_HeadArmor] != None)
        ++SpawnInventoryCount;

    if (Spec.LoadOutSpec[Pocket.Pocket_PrimaryWeapon] != None && RoundPawn.GetActiveItem() == None)
        Bot.EquipSlot(int(EquipmentSlot.Slot_PrimaryWeapon));
}

function string BuildEquipmentContext()
{
    local DynamicLoadOutSpec Spec;
    local HandheldEquipment Active;
    local string Info;

    EquipmentChoice = "";
    if (NetPlayer(RoundPawn) == None)
        return "";
    Spec = NetPlayer(RoundPawn).GetLoadOutSpec();
    if (Spec == None)
        return "";

    Active = RoundPawn.GetActiveItem();
    if (Spec.LoadOutSpec[Pocket.Pocket_PrimaryWeapon] != None)
        Info = Info $ " Carried primary: " $ Spec.LoadOutSpec[Pocket.Pocket_PrimaryWeapon].Name $ ".";
    if (Spec.LoadOutSpec[Pocket.Pocket_SecondaryWeapon] != None)
        Info = Info $ " Carried secondary: " $ Spec.LoadOutSpec[Pocket.Pocket_SecondaryWeapon].Name $ ".";
    if (Active != None)
    {
        Info = Info $ " Held item: " $ Active.Class.Name $ ".";
        if (Active.GetSlot() == EquipmentSlot.Slot_PrimaryWeapon
            && Spec.LoadOutSpec[Pocket.Pocket_SecondaryWeapon] != None)
            EquipmentChoice = "EQUIP_SECONDARY";
        else if (Active.GetSlot() == EquipmentSlot.Slot_SecondaryWeapon
            && Spec.LoadOutSpec[Pocket.Pocket_PrimaryWeapon] != None)
            EquipmentChoice = "EQUIP_PRIMARY";
    }
    return Info;
}

function StartEquipmentCheck()
{
    if (Bot == None || MovePawn == None || Bot.Pawn != MovePawn
        || !class'Pawn'.static.checkConscious(MovePawn))
    {
        FinishProbeMovement("stale");
        return;
    }

    RequestedSlot = int(EquipmentSlot.Slot_SecondaryWeapon);
    if (EquipmentChoice == "EQUIP_PRIMARY")
        RequestedSlot = int(EquipmentSlot.Slot_PrimaryWeapon);
    bEquipCheckPending = true;
    EquipDeadline = Level.TimeSeconds + 3.0;
    Bot.EquipSlot(RequestedSlot);
    SetTimer(0.2, true);
}

function CheckEquipment()
{
    local HandheldEquipment Active;

    if (Bot == None || MovePawn == None || Bot.Pawn != MovePawn)
    {
        bEquipCheckPending = false;
        FinishProbeMovement("stale");
        return;
    }

    Active = MovePawn.GetActiveItem();
    if (Active != None && int(Active.GetSlot()) == RequestedSlot
        && (!bOptiwandEquipPending || Active.IsIdle()))
    {
        bEquipCheckPending = false;
        if (bOptiwandEquipPending)
        {
            bOptiwandEquipPending = false;
            BeginOptiwandAnimation(Optiwand(Active));
            return;
        }
        if (EquipmentChoice == "EQUIP_PRIMARY")
            FinishProbeMovement("equipped_primary");
        else
            FinishProbeMovement("equipped_secondary");
    }
    else if (Level.TimeSeconds >= EquipDeadline)
    {
        bEquipCheckPending = false;
        bOptiwandEquipPending = false;
        FinishProbeMovement("equip_failed");
    }
}

function bool CarriesOptiwand()
{
    local DynamicLoadOutSpec Spec;

    if (NetPlayer(RoundPawn) == None)
        return false;
    Spec = NetPlayer(RoundPawn).GetLoadOutSpec();
    return Spec != None && (Spec.LoadOutSpec[Pocket.Pocket_EquipOne] == class'Optiwand'
        || Spec.LoadOutSpec[Pocket.Pocket_EquipTwo] == class'Optiwand');
}

function bool HasOpenLensPath(vector BodyLocation, vector Forward)
{
    local vector Lens;

    Lens = BodyLocation + Forward * class'Optiwand'.const.kOptiwandLength + vect(0,0,20);
    return MovePawn.FastTrace(Lens, BodyLocation);
}

function string GetDoorScanMode(SwatDoor TargetDoor)
{
    if (!TargetDoor.IsEmptyDoorway() && TargetDoor.IsClosed()
        && !TargetDoor.IsOpening() && !TargetDoor.IsBroken())
        return "under closed door";
    if (TargetDoor.IsOpening() || (!TargetDoor.IsEmptyDoorway()
        && !TargetDoor.IsBroken() && !TargetDoor.IsOpen()))
        return "";
    return "through open doorway";
}

function bool GetScanPose(Actor Target, string Mode, out vector StandAt, out rotator Heading)
{
    local SwatDoor TargetDoor;
    local MirrorPoint Corner;

    TargetDoor = SwatDoor(Target);
    if (TargetDoor != None && Mode != "" && Mode == GetDoorScanMode(TargetDoor))
    {
        TargetDoor.GetOpenPositions(MovePawn, false, StandAt, Heading);
        return true;
    }
    Corner = MirrorPoint(Target);
    if (Corner != None && Mode == "around corner")
    {
        StandAt = Corner.GetMirroringFromPoint();
        Heading = Rotator(Corner.GetMirroringToPoint() - StandAt);
        return true;
    }
    return false;
}

function bool CanReachScanPose(vector StandAt)
{
    return VSize((MovePawn.Location - StandAt) * vect(1,1,0)) <= 40.0
        && Abs(MovePawn.Location.Z - StandAt.Z) <= 45.0
        && MovePawn.FastTrace(StandAt, MovePawn.Location);
}

function bool HasScanApproach(vector StandAt)
{
    return Abs(MovePawn.Location.Z - StandAt.Z) <= 45.0
        && VSize(StandAt - MovePawn.Location) < 220.0
        && MovePawn.FastTrace(StandAt, MovePawn.Location);
}

function string DescribeNearbyScan()
{
    local SwatDoor Door;
    local string Room;

    Door = SwatDoor(OfferedScanTarget);
    if (Door == None)
        return " SCAN_NEARBY inspects " $ OfferedScanMode $ " at " $ OfferedScanTarget.Name $ ".";

    if (Door.ActorIsToMyLeft(MovePawn))
        Room = Door.RightRoomName;
    else
        Room = Door.LeftRoomName;
    if (Room != "")
        Room = " toward room " $ ZoneID(Room);
    return " SCAN_NEARBY inspects " $ OfferedScanMode $ " at door "
        $ Caps(string(Door.Name)) $ Room $ ".";
}

function FindNearbyScan()
{
    local SwatDoor TargetDoor;
    local MirrorPoint Corner;
    local vector StandAt;
    local rotator Heading;
    local float BestDistance, Distance;
    local string Mode;

    OfferedScanTarget = None;
    OfferedScanMode = "";
    BestDistance = 220.0;
    foreach DynamicActors(class'SwatDoor', TargetDoor)
    {
        if (VSize(TargetDoor.Location - MovePawn.Location) > 250.0)
            continue;
        Mode = GetDoorScanMode(TargetDoor);
        if (!GetScanPose(TargetDoor, Mode, StandAt, Heading) || !HasScanApproach(StandAt))
            continue;
        Distance = VSize(StandAt - MovePawn.Location);
        if (Distance < BestDistance)
        {
            BestDistance = Distance;
            OfferedScanTarget = TargetDoor;
            OfferedScanMode = Mode;
        }
    }
    foreach AllActors(class'MirrorPoint', Corner)
    {
        if (!GetScanPose(Corner, "around corner", StandAt, Heading) || !HasScanApproach(StandAt))
            continue;
        Distance = VSize(StandAt - MovePawn.Location);
        if (Distance < BestDistance)
        {
            BestDistance = Distance;
            OfferedScanTarget = Corner;
            OfferedScanMode = "around corner";
        }
    }
}

function StartOptiwandCheck()
{
    local vector StandAt;

    if (!CarriesOptiwand()
        || (ScanMode == "" && !HasOpenLensPath(MovePawn.Location, Vector(OptiwandHeading)))
        || (ScanMode != "" && (!GetScanPose(ScanTarget, ScanMode, StandAt, OptiwandHeading)
            || !CanReachScanPose(StandAt))))
    {
        FinishProbeMovement("scan_point_changed");
        return;
    }

    Disable('Tick');
    MovePawn.Velocity = vect(0,0,0);
    MovePawn.Acceleration = vect(0,0,0);
    Bot.SetRotation(OptiwandHeading);
    MovePawn.SetRotation(OptiwandHeading);
    MovePawn.DesiredRotation = OptiwandHeading;

    RequestedSlot = int(EquipmentSlot.Slot_Optiwand);
    bOptiwandEquipPending = true;
    bEquipCheckPending = true;
    EquipDeadline = Level.TimeSeconds + 3.0;
    Bot.EquipSlot(RequestedSlot);
    SetTimer(0.2, true);
}

function BeginOptiwandAnimation(Optiwand Tool)
{
    local name Sequence;

    Sequence = 'sUseOptiwandCorner';
    if (ScanMode == "under closed door")
        Sequence = 'sUseOptiwand';
    if (Tool == None || !MovePawn.HasAnim(Sequence))
    {
        FinishProbeMovement("scan_animation_unavailable");
        return;
    }
    MovePawn.AnimPlayEquipment(kAPT_Normal, Sequence, 0.1);
    bScanAnimating = true;
    ScanSampleTime = Level.TimeSeconds + 0.4;
    log("LLM LAN Optiwand: animation " $ Sequence $ " mode " $ ScanMode);
}

function ReadOptiwandView(Optiwand Tool)
{
    local vector CameraLocation, Offset, HitLocation, HitNormal, StandAt;
    local SwatDoor TargetDoor;
    local HandheldEquipmentModel LensModel;
    local name LensBone;
    local rotator CameraRotation;
    local Controller Other;
    local Pawn Seen;
    local string Observation, Side;

    if (Tool == None)
    {
        FinishProbeMovement("scan_unavailable");
        return;
    }

    CameraRotation = OptiwandHeading;
    if (ScanMode != "" && (!GetScanPose(ScanTarget, ScanMode, StandAt, CameraRotation)
        || !CanReachScanPose(StandAt)))
    {
        FinishProbeMovement("scan_point_changed");
        return;
    }

    TargetDoor = SwatDoor(ScanTarget);
    if (TargetDoor != None)
    {
        LensBone = 'OptiwandLEFT';
        if (TargetDoor.ActorIsToMyLeft(MovePawn))
            LensBone = 'OptiwandRIGHT';
        CameraLocation = TargetDoor.GetBoneCoords(LensBone, true).Origin;
        if (CameraLocation == vect(0,0,0) || VSize(CameraLocation - MovePawn.Location) > 160.0
            || ((CameraLocation - MovePawn.Location) Dot Vector(CameraRotation)) <= 0
            || (ScanMode == "through open doorway" && !MovePawn.FastTrace(CameraLocation, MovePawn.Location)))
        {
            FinishProbeMovement("scan_lens_blocked");
            return;
        }
    }
    else if (ScanMode == "around corner")
    {
        LensModel = Tool.GetThirdPersonModel();
        if (LensModel != None)
            CameraLocation = LensModel.GetBoneCoords('Lens', true).Origin;
        if (CameraLocation == vect(0,0,0) || VSize(CameraLocation - MovePawn.Location) > 120.0
            || ((CameraLocation - MovePawn.Location) Dot Vector(CameraRotation)) <= 0
            || !MovePawn.FastTrace(CameraLocation, MovePawn.Location))
        {
            FinishProbeMovement("scan_lens_unavailable");
            return;
        }
    }
    else
    {
        Tool.ResolveInitialLocationAndRotation(CameraLocation, CameraRotation);
        if (!MovePawn.FastTrace(CameraLocation, MovePawn.Location))
        {
            FinishProbeMovement("scan_lens_blocked");
            return;
        }
    }

    if (ScanTarget == None)
        Observation = "Optiwand open sightline from " $ CameraLocation $ ".";
    else
        Observation = "Optiwand " $ ScanMode $ " from " $ CameraLocation $ ".";
    for (Other = Level.ControllerList; Other != None && OptiwandVisibleCount < 5; Other = Other.NextController)
    {
        Seen = Other.Pawn;
        if (Seen == MovePawn || !class'Pawn'.static.checkConscious(Seen))
            continue;
        Offset = Seen.Location - CameraLocation;
        if (VSize(Offset) > 800.0 || (Normal(Offset) Dot Vector(CameraRotation)) < 0.65
            || MovePawn.Trace(HitLocation, HitNormal, Seen.Location, CameraLocation, true) != Seen)
            continue;
        Side = "other character";
        if (IsTeammate(Other))
            Side = "teammate";
        ++OptiwandVisibleCount;
        Observation = Observation $ " Saw " $ Side $ " at lens-relative offset " $ Offset $ ".";
    }
    if (OptiwandVisibleCount == 0)
        Observation = Observation $ " No character detected in the camera view.";
    LastOptiwandObservation = Observation;
    log("LLM LAN " $ Observation);
    bUnreportedScan = true;
    if (SwatPlayer(MovePawn).GetEquipmentAtSlot(EquipmentSlot.Slot_PrimaryWeapon) != None)
        Bot.EquipSlot(int(EquipmentSlot.Slot_PrimaryWeapon));
    else if (SwatPlayer(MovePawn).GetEquipmentAtSlot(EquipmentSlot.Slot_SecondaryWeapon) != None)
        Bot.EquipSlot(int(EquipmentSlot.Slot_SecondaryWeapon));
    FinishProbeMovement("optiwand_observed");
}

function string ZoneID(string Label)
{
    local string Result, Letter;
    local int I;

    Label = Caps(Label);
    for (I = 0; I < Len(Label); ++I)
    {
        Letter = Mid(Label, I, 1);
        if (InStr("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", Letter) < 0)
            Letter = "_";
        Result = Result $ Letter;
    }
    return Result;
}

// Door markers can be near floor level. Movement uses the pawn's center.
function vector GetZoneApproach(SwatDoor Door, out rotator Heading)
{
    local vector Approach, HitLocation, HitNormal;

    Door.GetOpenPositions(MovePawn, false, Approach, Heading);
    if (MovePawn.Trace(HitLocation, HitNormal, Approach - vect(0,0,90),
        Approach + vect(0,0,60), false) != None && HitNormal.Z > 0.65)
        Approach.Z = HitLocation.Z + MovePawn.CollisionHeight + 2.0;
    return Approach;
}

function StageDoorTest()
{
    local SwatDoor Door;
    local vector Approach;
    local rotator Heading;

    foreach AllActors(class'SwatDoor', Door)
    {
        if (Door.LeftRoomName == "" || Door.RightRoomName == "" || Door.LeftRoomName ~= Door.RightRoomName
            || (!Door.IsClosed() || Door.IsEmptyDoorway() || Door.IsLocked() != bLockedDoorTest || Door.IsWedged() || Door.IsBroken()))
            continue;
        Approach = GetZoneApproach(Door, Heading);
        if (IsSupported(MovePawn, Approach) && MovePawn.SetLocation(Approach))
        {
            Bot.SetRotation(Heading);
            MovePawn.SetRotation(Heading);
            log("SwatAI_LLM: staged door test at " $ Door.Name $ " " $ Approach);
            return;
        }
    }
    log("SwatAI_LLM: door test could not find a matching signed door. Locked required: " $ bLockedDoorTest);
}

function int FindBlockedZoneDoor(string DoorName)
{
    local int I;

    for (I = 0; I < BlockedZoneDoorCount; ++I)
        if (BlockedZoneDoorNames[I] ~= DoorName)
            return I;
    return -1;
}

function RememberBlockedZoneDoor(SwatDoor Door)
{
    if (Door == None || FindBlockedZoneDoor(string(Door.Name)) >= 0)
        return;
    if (BlockedZoneDoorCount < 16)
    {
        BlockedZoneDoorNames[BlockedZoneDoorCount] = string(Door.Name);
        ++BlockedZoneDoorCount;
    }
}

function bool IsRememberedZoneDoorBlocked(SwatDoor Door)
{
    local int Index, I;

    if (Door == None)
        return false;
    Index = FindBlockedZoneDoor(string(Door.Name));
    if (Index < 0)
        return false;
    if (Door.IsLocked() || Door.IsWedged())
        return true;

    // Door state changed, so let the model reconsider this passage.
    for (I = Index; I < BlockedZoneDoorCount - 1; ++I)
        BlockedZoneDoorNames[I] = BlockedZoneDoorNames[I + 1];
    --BlockedZoneDoorCount;
    BlockedZoneDoorNames[BlockedZoneDoorCount] = "";
    return false;
}

function OfferZoneTransition(out string Context)
{
    local SwatDoor Door;
    local vector Approach;
    local rotator Heading;
    local float Distance, Best;


    AlternateDoors.Length = 0;
    ZoneAction = "";
    bUnlockOffered = false;
    bOpenOffered = false;
    bApproachOffered = false;
    ZoneDoor = None;
    Best = 280.0;
    foreach AllActors(class'SwatDoor', Door)
    {
        if (Door.LeftRoomName == "" || Door.RightRoomName == "" || Door.LeftRoomName ~= Door.RightRoomName
            || VSize(Door.Location - MoveStart) >= 400.0)
            continue;
        if (Door == LastCollisionDoor && VSize(MoveStart - LastDoorCollisionPosition) < 70.0)
            continue;
        Approach = GetZoneApproach(Door, Heading);
        Distance = VSize(Approach - MoveStart);
        if (Distance >= 280.0 || Abs(Approach.Z - MoveStart.Z) > 45.0
            || !MovePawn.FastTrace(Approach, MoveStart))
            continue;
        if (Distance > 12.0)
            AlternateDoors[AlternateDoors.Length] = Door;
        if (Distance < Best)
        {
            ZoneDoor = Door;
            Best = Distance;
        }
    }
    if (ZoneDoor == None)
        return;
    log("SwatAI_LLM: offered zone transition via " $ ZoneDoor.Name $ " at " $ MoveStart);
    BindZoneDoor();
    Approach = GetZoneApproach(ZoneDoor, Heading);
    Distance = VSize((Approach - MoveStart) * vect(1,1,0));
    bApproachOffered = Distance > 12.0;
    bUnlockOffered = Distance <= 24.0 && CanUnlockZoneDoor();
    bOpenOffered = Distance <= 24.0 && FindZoneDoorUse() != None;
    if (IsRememberedZoneDoorBlocked(ZoneDoor))
        ZoneAction = "";
    Context = Context $ " Nearby door: " $ ZoneDoor.Name $ " from " $ ZoneFrom $ " to " $ ZoneTarget
        $ ", distance in game units " $ int(Best) $ ", door " $ DescribeZoneDoor(ZoneDoor) $ ".";
}

function string DescribeZoneDoor(SwatDoor Door)
{
    if (Door.IsOpen() || Door.IsBroken() || Door.IsEmptyDoorway())
        return "open";
    if (Door.IsWedged())
        return "wedged";
    if (Door.IsLocked())
        return "locked";
    return "closed";
}

function BindZoneDoor()
{
    bZoneLeft = ZoneDoor.ActorIsToMyLeft(MovePawn);
    ZoneFrom = ZoneID(ZoneDoor.LeftRoomName);
    ZoneTarget = ZoneID(ZoneDoor.RightRoomName);
    if (!bZoneLeft)
    {
        ZoneFrom = ZoneID(ZoneDoor.RightRoomName);
        ZoneTarget = ZoneID(ZoneDoor.LeftRoomName);
    }
    ZoneAction = "MOVE_TO " $ ZoneTarget $ " VIA " $ Caps(string(ZoneDoor.Name));
}

function OfferAlternateDoors(out string Prompt, out string Context)
{
    local int I;
    local SwatDoor Door;
    local string Target;

    for (I = AlternateDoors.Length - 1; I >= 0; --I)
        if (AlternateDoors[I] == ZoneDoor)
            AlternateDoors.Remove(I, 1);
    if (AlternateDoors.Length > 4)
        AlternateDoors.Length = 4;
    for (I = 0; I < AlternateDoors.Length; ++I)
    {
        Door = AlternateDoors[I];
        if (Door.ActorIsToMyLeft(MovePawn))
            Target = ZoneID(Door.RightRoomName);
        else
            Target = ZoneID(Door.LeftRoomName);
        Prompt = Prompt $ ", APPROACH_ALT_" $ (I + 1);
        Context = Context $ " APPROACH_ALT_" $ (I + 1) $ " approaches " $ Door.Name
            $ " toward " $ Target $ ", door " $ DescribeZoneDoor(Door) $ ".";
    }
}

function ICanBeUsed FindZoneDoorUse()
{
    local array<Actor> Models;
    local ICanBeUsed DoorUse;
    local int I;

    if (ZoneDoor == None || !ZoneDoor.IsClosed() || ZoneDoor.IsOpening()
        || ZoneDoor.IsLocked() || ZoneDoor.IsWedged() || ZoneDoor.IsBroken()
        || ZoneDoor.IsEmptyDoorway())
        return None;

    Models = ZoneDoor.GetDoorModels();
    for (I = 0; I < Models.Length; ++I)
    {
        DoorUse = ICanBeUsed(Models[I]);
        if (DoorUse != None && DoorUse.CanBeUsedNow())
            return DoorUse;
    }
    return None;
}

function StartZoneOpen()
{
    local ICanBeUsed DoorUse;
    local rotator Heading;
    local vector Approach;

    DoorUse = FindZoneDoorUse();
    if (DoorUse == None || MovePawn == None || Bot == None || Bot.Pawn != MovePawn
        || !class'Pawn'.static.checkConscious(MovePawn))
    {
        FinishProbeMovement("open_stale");
        return;
    }
    Approach = GetZoneApproach(ZoneDoor, Heading);
    if (VSize((MovePawn.Location - Approach) * vect(1,1,0)) > 24.0 || !MovePawn.FastTrace(Approach, MovePawn.Location))
    {
        FinishProbeMovement("open_stale");
        return;
    }
    bOpenPending = true;
    MoveDeadline = Level.TimeSeconds + 8.0;
    Bot.SetRotation(Heading);
    MovePawn.SetRotation(Heading);
    Bot.ServerRequestInteract(DoorUse, "");
    Enable('Tick');
}

function bool CanUnlockZoneDoor()
{
    local SwatPlayer Player;

    Player = SwatPlayer(MovePawn);
    return Player != None && ZoneDoor != None && !ZoneDoor.IsWedged()
        && ZoneDoor.CanBeUsedByToolkitNow()
        && Toolkit(Player.GetEquipmentAtSlot(EquipmentSlot.Slot_Toolkit)) != None;
}

function StartZoneUnlock()
{
    local rotator Heading;
    local vector Approach;

    if (!CanUnlockZoneDoor() || Bot == None || Bot.Pawn != MovePawn
        || !class'Pawn'.static.checkConscious(MovePawn))
    {
        FinishProbeMovement("unlock_stale");
        return;
    }
    Approach = GetZoneApproach(ZoneDoor, Heading);
    if (VSize((MovePawn.Location - Approach) * vect(1,1,0)) > 24.0 || !MovePawn.FastTrace(Approach, MovePawn.Location))
    {
        FinishProbeMovement("unlock_stale");
        return;
    }
    bUnlockPending = true;
    bUnlockRequested = false;
    MoveDeadline = Level.TimeSeconds + 8.0 + ZoneDoor.GetQualifyTimeForToolkit();
    Bot.SetRotation(Heading);
    MovePawn.SetRotation(Heading);
    Bot.EquipSlot(int(EquipmentSlot.Slot_Toolkit));
    Enable('Tick');
}

function AdvanceZoneUnlock()
{
    local Toolkit Tool;

    if (ZoneDoor == None)
        FinishProbeMovement("unlock_stale");
    else if (!ZoneDoor.IsLocked())
        FinishProbeMovement("unlocked");
    else if (ZoneDoor.IsWedged() || Level.TimeSeconds >= MoveDeadline)
        FinishProbeMovement("unlock_not_confirmed");
    else if (!bUnlockRequested)
    {
        Tool = Toolkit(MovePawn.GetActiveItem());
        if (Tool != None && Tool.IsIdle())
        {
            bUnlockRequested = true;
            SwatPlayer(MovePawn).ServerRequestQualify(ZoneDoor);
        }
    }
}

function StartZoneTransition(bool ApproachOnly)
{
    local rotator Heading;
    local vector Forward;

    bZoneMoving = true;
    bApproachOnly = ApproachOnly;
    bZoneCrossing = false;
    ZoneObserved = "";
    ZoneReason = "";
    ZoneStarted = Level.TimeSeconds;
    if (ZoneDoor == None || MovePawn == None || Bot == None || Bot.Pawn != MovePawn
        || !class'Pawn'.static.checkConscious(MovePawn) || VSize(MovePawn.Location - MoveStart) > 12.0
        || ZoneDoor.ActorIsToMyLeft(MovePawn) != bZoneLeft)
    {
        FinishProbeMovement("stale");
        return;
    }
    MoveDestination = GetZoneApproach(ZoneDoor, Heading);
    Forward = Normal((ZoneDoor.Location - MoveDestination) * vect(1,1,0));
    ZoneExit = ZoneDoor.Location + Forward * FMax(64.0, MovePawn.CollisionRadius * 2.0);
    ZoneExit.Z = MoveDestination.Z;
    bMovingToAnchor = false;
    MoveDeadline = Level.TimeSeconds + 12.0;
    LastMoveProgress = Level.TimeSeconds;
    Enable('Tick');
}

function AdvanceZoneTransition()
{
    if (bApproachOnly)
    {
        FinishProbeMovement("approached_door");
        return;
    }
    if (bZoneCrossing)
    {
        if (ZoneDoor.ActorIsToMyLeft(MovePawn) != bZoneLeft)
        {
            if (Level.AIRepo != None && MovePawn.GetRoomName() != '')
                ZoneObserved = ZoneID(string(MovePawn.GetRoomName()));
            else if (ZoneDoor.ActorIsToMyLeft(MovePawn))
                ZoneObserved = ZoneID(ZoneDoor.LeftRoomName);
            else
                ZoneObserved = ZoneID(ZoneDoor.RightRoomName);
            if (ZoneObserved == ZoneTarget)
            {
                FinishProbeMovement("arrived");
            }
            else
            {
                ZoneReason = "target_room_unconfirmed";
                FinishProbeMovement("unreachable");
            }
        }
        else
        {
            ZoneReason = "still_on_origin_side";
            FinishProbeMovement("unreachable");
        }
        return;
    }
    if (ZoneDoor.IsOpen() || ZoneDoor.IsBroken() || ZoneDoor.IsEmptyDoorway())
    {
        bZoneCrossing = true;
        MoveDestination = ZoneExit;
        LastMoveProgress = Level.TimeSeconds;
        return;
    }
    ZoneReason = "closed";
    if (ZoneDoor.IsWedged())
        ZoneReason = "wedged";
    else if (ZoneDoor.IsLocked())
        ZoneReason = "locked";
    FinishProbeMovement("blocked_door");
}

function SendSpawnSnapshot()
{
    local HTTP.Message Message;
    local string URL, Prompt, Context;
    local int i, ScanOptions;
    local vector Heading;

    if (Level.Game.bGameEnded || Bot == None || Bot.Pawn != RoundPawn || !class'Pawn'.static.checkConscious(RoundPawn)
        || Bot.PlayerReplicationInfo == None || Client == None)
        return;
    if (Requester != None)
    {
        ScheduleDecision(0.5);
        return;
    }

    Message = Spawn(class'HTTP.Message');
    if (Message == None)
        return;
    ++DecisionNumber;
    if (DecisionNumber == 1)
        VerifySpawnLoadout();
    MovePawn = RoundPawn;
    if (bDoorTest && DecisionNumber == 1)
        StageDoorTest();
    if (DecisionNumber == 1 && LLMLANProbeGameInfo(Level.Game) != None
        && LLMLANProbeGameInfo(Level.Game).bStairDiagnostic
        && NetPlayer(MovePawn) != None && NetPlayer(MovePawn).IsTheVIP())
        log("SwatAI_LLM: stair diagnostic staging=" $ MovePawn.SetLocation(vect(-685.83,-1352.16,151.95)));
    MoveStart = MovePawn.Location;
    FindMoveOptions();
    if (bHasPreviousMove && MoveOptions.Length > 1)
        for (i = MoveOptions.Length - 1; i >= 0 && MoveOptions.Length > 1; --i)
            if (VSize(MoveOptions[i] - PreviousMoveOrigin) < 40.0)
                MoveOptions.Remove(i, 1);
    bInspectAtDestination = false;
    bOptiwandEquipPending = false;
    OptiwandVisibleCount = 0;
    OfferedOptiwand[0] = 0;
    OfferedOptiwand[1] = 0;
    bSpawnSnapshotPending = true;
    Prompt = "Return one bare action token. Allowed tokens: WAIT";
    Context = "Bot " $ Bot.PlayerReplicationInfo.PlayerName
        $ ", team " $ Bot.PlayerReplicationInfo.Team.TeamIndex $ ", current position " $ MoveStart $ ", facing vector " $ Vector(MovePawn.Rotation) $ ".";
    Context = Context $ BuildVIPLandmarks();
    Context = Context $ BuildLocalObservations() $ BuildEquipmentContext();
    for (i = 0; i < TeamMessages.Length; ++i)
        Context = Context $ " Team chat observation: [" $ TeamMessages[i] $ "]";
    if (CanReportOptiwand())
    {
        Prompt = Prompt $ ", REPORT_SCAN";
        Context = Context $ " REPORT_SCAN shares your latest in-game camera observation with your own team.";
    }
    OfferedScanTarget = None;
    ScanTarget = None;
    ScanMode = "";
    if (CarriesOptiwand())
    {
        Context = Context $ " Carried Optiwand can inspect a marked corner or doorway.";
        FindNearbyScan();
        if (OfferedScanTarget != None)
        {
            ++ScanOptions;
            Prompt = Prompt $ ", SCAN_NEARBY";
            Context = Context $ DescribeNearbyScan();
        }
    }
    if (LastOptiwandObservation != "")
        Context = Context $ " Prior camera observation (may be stale): " $ LastOptiwandObservation;
    if (RecentMovement != "")
        Context = Context $ " Prior movement: " $ RecentMovement $ ".";
    for (i = 0; i < MoveOptions.Length; ++i)
    {
        Prompt = Prompt $ ", MOVE_" $ string(i + 1);
        Context = Context $ " Point " $ string(i + 1) $ " is at " $ MoveOptions[i] $ ".";
        Context = Context $ DescribeMoveOption(MoveOptions[i]);
        Heading = Normal((MoveOptions[i] - MoveStart) * vect(1,1,0));
        if (GameModeVIP(SwatGameInfo(Level.Game).GetGameMode()) == None && CarriesOptiwand() && HasOpenLensPath(MoveOptions[i], Heading))
        {
            OfferedOptiwand[i] = 1;
            ++ScanOptions;
            Prompt = Prompt $ ", SCAN_" $ string(i + 1);
        }
    }
    OfferZoneTransition(Context);
    OfferAlternateDoors(Prompt, Context);
    OfferStairTransition(Prompt, Context);
    if (CanUseCombatTarget())
    {
        Context = Context $ " Combat target: " $ OfferedOpponent.Controller.PlayerReplicationInfo.PlayerName $ ".";
        Prompt = Prompt $ ", AIM";
        if (FiredWeapon(MovePawn.GetActiveItem()) != None && MovePawn.GetActiveItem().IsIdle())
            Prompt = Prompt $ ", FIRE";
    }
    if (GetVIPTool("TASE_VIP") != None)
        Prompt = Prompt $ ", TASE_VIP";
    if (GetVIPTool("SPRAY_VIP") != None)
        Prompt = Prompt $ ", SPRAY_VIP";
    if (CanUseVIPFlashbang())
        Prompt = Prompt $ ", THROW_FLASHBANG_VIP";
    if (CanUseCombatTarget() && HasFlashbang())
        Prompt = Prompt $ ", THROW_FLASHBANG";
    if (OfferedExtraction != None)
    {
        Prompt = Prompt $ ", REACH_EXTRACTION";
        Context = Context $ " You are in the extraction area. REACH_EXTRACTION enters the actual circle.";
    }
    VIPAction = "";
    if (NetPlayer(MovePawn) != None && NetPlayer(MovePawn).IsTheVIP())
        Context = Context $ " You are the VIP. Reach the escape point.";
    if (CanUseVIPAction(true))
        VIPAction = "ARREST_VIP";
    else if (CanUseVIPAction(false))
        VIPAction = "FREE_VIP";
    if (VIPAction != "")
        Prompt = Prompt $ ", " $ VIPAction;
    if (bApproachOffered)
    {
        Prompt = Prompt $ ", APPROACH_DOOR";
        Context = Context $ " APPROACH_DOOR moves to the near side of the door and stops.";
    }
    if (bOpenOffered)
    {
        Prompt = Prompt $ ", OPEN_DOOR";
        Context = Context $ " OPEN_DOOR opens the nearby door without crossing it.";
    }
    if (bUnlockOffered)
    {
        Prompt = Prompt $ ", UNLOCK_DOOR";
        Context = Context $ " UNLOCK_DOOR unlocks the nearby door and leaves it closed.";
    }
    if (ScanOptions > 0)
    {
        EquipmentChoice = "";
        Prompt = Prompt $ ". SCAN actions go to the indicated scan position and inspect using the Optiwand. "
            $ "Scan only when the result could change your next decision.";

    }
    else if (DecisionNumber == 2 && EquipmentChoice != "")
        Prompt = Prompt $ ", " $ EquipmentChoice $ ". The local test asks you to switch to the other carried item now. Choose " $ EquipmentChoice $ " to do that or WAIT.";
    else
    {
        EquipmentChoice = "";
        Prompt = Prompt $ ". Move only if the step advances your current objective. Avoid returning to the point you just left without a reason. WAIT is valid.";
    }
    if (ZoneAction != "")
        Prompt = Prompt $ " Alternatively return exactly " $ ZoneAction $ ".";
    Prompt = Prompt $ " No explanation.";
    Message.AddQueryString("prompt", Prompt);
    Message.AddQueryString("context", Context);
    if (ZoneAction != "")
        Message.AddQueryString("zone_action", ZoneAction);
    if (DecisionNumber == 1)
        Message.AddQueryString("map_layout", ReadKnownTopology());
    URL = "http://127.0.0.1:8000/swat-command?lan_step=" $ Bot.PlayerReplicationInfo.PlayerID
        $ "&cycle=" $ DecisionNumber $ "&named_room=" $ int(bNamedRoomSnapshot)
        $ "&visible=" $ VisiblePawnCount $ "&room_links=" $ KnownRoomLinks $ "&loadout=" $ LoadoutSelection
        $ "&inventory=" $ SpawnInventoryCount $ "&fallback=" $ int(bLoadoutFallback)
        $ "&holding=" $ int(RoundPawn.GetActiveItem() != None) $ "&scans=" $ ScanOptions;
    Client.Send(Message, URL, 'POST', self, 1, false, true);
}

function bool CanReportOptiwand()
{
    return bUnreportedScan;
}

function bool HasFlashbang()
{
    return SwatPlayer(MovePawn) != None
        && FlashbangGrenade(SwatPlayer(MovePawn).GetEquipmentAtSlot(EquipmentSlot.Slot_Flashbang)) != None;
}

function bool CanUseVIPFlashbang()
{
    return HasFlashbang() && CanUseCombatTarget(SeenVIP, true);
}

function bool CanUseCombatTarget(optional NetPlayer Target, optional bool AllowVIP)
{
    local NetPlayer Player;
    local vector Offset;

    Player = NetPlayer(MovePawn);
    if (Target == None && !AllowVIP)
        Target = OfferedOpponent;
    if (Player == None || Bot == None || Bot.Pawn != Player || Target == None
        || Target.Controller == None || Target.Controller.PlayerReplicationInfo == None
        || Target.Controller.PlayerReplicationInfo.Team == None
        || IsTeammate(Target.Controller) || Target.IsTheVIP() != AllowVIP
        || Target.IsArrested() || !class'Pawn'.static.checkConscious(OfferedOpponent)
        || !class'Pawn'.static.checkConscious(Player) || Player.IsArrested() || Player.IsNonlethaled())
        return false;
    Offset = Target.Location - Player.Location;
    return VSize(Offset) <= 900.0 && Player.LineOfSightTo(Target);
}

function AimAtCombatTarget(optional NetPlayer Target)
{
    local rotator Heading;

    if (Target == None)
        Target = OfferedOpponent;
    Heading = Rotator(Target.Location - MovePawn.Location);
    Bot.SetRotation(Heading);
    MovePawn.DesiredRotation = Heading;
    MovePawn.SetRotation(Heading);
}

function StartCombatAction(string Choice)
{
    local HandheldEquipment Item;

    bThrowAtVIP = Choice == "THROW_FLASHBANG_VIP";
    if ((bThrowAtVIP && !CanUseVIPFlashbang()) || (!bThrowAtVIP && !CanUseCombatTarget()))
    {
        FinishProbeMovement("combat_stale");
        return;
    }
    Item = MovePawn.GetActiveItem();
    if (Choice == "AIM")
    {
        AimAtCombatTarget();
        FinishProbeMovement("aimed");
    }
    else if (Choice == "FIRE" && FiredWeapon(Item) != None && Item.IsIdle())
    {
        AimAtCombatTarget();
        Bot.Fire();
        FinishProbeMovement("fire_requested");
    }
    else if ((Choice == "THROW_FLASHBANG" || bThrowAtVIP)
        && FlashbangGrenade(SwatPlayer(MovePawn).GetEquipmentAtSlot(EquipmentSlot.Slot_Flashbang)) != None)
    {
        bThrowPending = true;
        bThrowStarted = false;
        MoveDeadline = Level.TimeSeconds + 8.0;
        Bot.EquipSlot(int(EquipmentSlot.Slot_Flashbang));
        Enable('Tick');
    }
    else
        FinishProbeMovement("combat_stale");
}

function FiredWeapon GetVIPTool(string Choice)
{
    local FiredWeapon Tool;
    local SwatPlayer Player;

    if (!CanUseCombatTarget(SeenVIP, true))
        return None;
    Player = SwatPlayer(MovePawn);
    if (Choice == "TASE_VIP")
        Tool = Taser(Player.GetEquipmentAtSlot(EquipmentSlot.Slot_SecondaryWeapon));
    else if (Choice == "SPRAY_VIP")
        Tool = PepperSpray(Player.GetEquipmentAtSlot(EquipmentSlot.Slot_PepperSpray));
    if (Tool == None || VSize(SeenVIP.Location - MovePawn.Location) > Tool.Range)
        return None;
    return Tool;
}

function AdvanceVIPTool()
{
    local FiredWeapon Tool;

    Tool = GetVIPTool(VIPToolPending);
    if (Tool == None)
        FinishProbeMovement("vip_tool_stale");
    else if (Level.TimeSeconds >= MoveDeadline)
        FinishProbeMovement("vip_tool_not_ready");
    else if (Tool == MovePawn.GetActiveItem() && Tool.IsIdle())
    {
        AimAtCombatTarget(SeenVIP);
        Bot.Fire();
        FinishProbeMovement("vip_tool_use_requested");
    }
}

function BeginProbeMovement(string Choice)
{
    local int Index;
    local FiredWeapon VIPTool;
    local vector ScanPosition;
    local rotator ScanHeading;

    Choice = Caps(class'Utils.StringUtils'.static.Strip(Choice));
    if (Right(Choice, 1) == ".")
        Choice = Left(Choice, Len(Choice) - 1);
    if (EquipmentChoice != "" && Choice == EquipmentChoice)
    {
        StartEquipmentCheck();
        return;
    }

    for (Index = 0; Index < AlternateDoors.Length; ++Index)
    {
        if (Choice == ("APPROACH_ALT_" $ (Index + 1)))
        {
            ZoneDoor = AlternateDoors[Index];
            if (ZoneDoor == None)
                FinishProbeMovement("stale");
            else
            {
                BindZoneDoor();
                StartZoneTransition(true);
            }
            return;
        }
    }

    if (Choice == "TASE_VIP" || Choice == "SPRAY_VIP")
    {
        VIPTool = GetVIPTool(Choice);
        if (VIPTool == None)
        {
            FinishProbeMovement("vip_tool_stale");
            return;
        }
        VIPToolPending = Choice;
        MoveDeadline = Level.TimeSeconds + 8.0;
        if (VIPTool != MovePawn.GetActiveItem())
            Bot.EquipSlot(int(VIPTool.GetSlot()));
        Enable('Tick');
        return;
    }

    if (Choice == "AIM" || Choice == "FIRE" || Choice == "THROW_FLASHBANG" || Choice == "THROW_FLASHBANG_VIP")
    {
        StartCombatAction(Choice);
        return;
    }

    if (Choice == "TAKE_STAIRS" && StairTarget != "")
    {
        if (MovePawn == None || Bot == None || Bot.Pawn != MovePawn
            || !class'Pawn'.static.checkConscious(MovePawn) || VSize(MovePawn.Location - MoveStart) > 12.0)
        {
            FinishProbeMovement("stale");
            return;
        }
        bStairMoving = true;
        bMovingToAnchor = false;
        MoveAnchor = None;
        MoveDeadline = Level.TimeSeconds + 30.0;
        LastMoveProgress = Level.TimeSeconds;
        if (!SetStairWaypoint())
            FinishProbeMovement("unreachable");
        else
            Enable('Tick');
        return;
    }

    if (Choice == "REACH_EXTRACTION" && OfferedExtraction != None)
    {
        if (MovePawn == None || Bot == None || Bot.Pawn != MovePawn
            || NetPlayer(MovePawn) == None || !NetPlayer(MovePawn).IsTheVIP()
            || NetPlayer(MovePawn).IsArrested() || !class'Pawn'.static.checkConscious(MovePawn)
            )
        {
            FinishProbeMovement("extraction_stale");
            return;
        }
        bExtractionPending = true;
        bMovingToAnchor = false;
        MoveAnchor = None;
        MoveDeadline = Level.TimeSeconds + 30.0;
        if (!SetExtractionWaypoint())
        {
            FinishProbeMovement("extraction_unreachable");
            return;
        }
        Enable('Tick');
        return;
    }

    if (VIPAction != "" && Choice == VIPAction)
    {
        if (!CanUseVIPAction(Choice == "ARREST_VIP"))
        {
            FinishProbeMovement("vip_stale");
            return;
        }
        bVIPPending = true;
        bVIPRequested = false;
        MoveDeadline = Level.TimeSeconds + 20.0;
        Bot.EquipSlot(int(VIPSlot(Choice == "ARREST_VIP")));
        Enable('Tick');
        return;
    }

    if (Choice == "APPROACH_DOOR" && bApproachOffered)
    {
        StartZoneTransition(true);
        return;
    }

    if (Choice == "OPEN_DOOR" && bOpenOffered)
    {
        StartZoneOpen();
        return;
    }

    if (Choice == "UNLOCK_DOOR" && bUnlockOffered)
    {
        StartZoneUnlock();
        return;
    }

    if (ZoneAction != "" && Choice == ZoneAction)
    {
        StartZoneTransition(false);
        return;
    }

    if (Choice == "REPORT_SCAN" && CanReportOptiwand() && MovePawn != None && Bot != None
        && Bot.Pawn == MovePawn && class'Pawn'.static.checkConscious(MovePawn))
    {
        bUnreportedScan = false;
        Level.Game.BroadcastTeam(Bot, Left(LastOptiwandObservation, 140), 'TeamSay');
        FinishProbeMovement("reported_scan");
        return;
    }

    if (Choice == "SCAN_NEARBY" && OfferedScanTarget != None)
    {
        if (MovePawn == None || Bot == None || Bot.Pawn != MovePawn
            || !class'Pawn'.static.checkConscious(MovePawn) || VSize(MovePawn.Location - MoveStart) > 12.0)
        {
            FinishProbeMovement("stale");
            return;
        }
        ScanTarget = OfferedScanTarget;
        ScanMode = OfferedScanMode;
        if (!GetScanPose(ScanTarget, ScanMode, ScanPosition, ScanHeading) || !HasScanApproach(ScanPosition))
        {
            FinishProbeMovement("scan_point_changed");
            return;
        }
        MoveDestination = ScanPosition;
        bInspectAtDestination = true;
        bMovingToAnchor = false;
        MoveDeadline = Level.TimeSeconds + 12.0;
        LastMoveProgress = Level.TimeSeconds;
        Enable('Tick');
        return;
    }

    if (Choice == "MOVE_1" || (Choice == "SCAN_1" && OfferedOptiwand[0] != 0))
        Index = 0;
    else if (Choice == "MOVE_2" || (Choice == "SCAN_2" && OfferedOptiwand[1] != 0))
        Index = 1;
    else
    {
        if (Choice ~= "WAIT")
            FinishProbeMovement("wait");
        else
            FinishProbeMovement("invalid_choice");
        return;
    }

    if (Index >= MoveOptions.Length || MovePawn == None || Bot == None || Bot.Pawn != MovePawn
        || !class'Pawn'.static.checkConscious(MovePawn) || VSize(MovePawn.Location - MoveStart) > 12.0)
    {
        FinishProbeMovement("stale");
        return;
    }

    MoveDestination = MoveOptions[Index];
    bInspectAtDestination = Left(Choice, 5) == "SCAN_";
    OptiwandHeading = Rotator((MoveDestination - MoveStart) * vect(1,1,0));
    bMovingToAnchor = MoveAnchor != None;
    MoveDeadline = Level.TimeSeconds + 12.0;
    LastMoveProgress = Level.TimeSeconds;
    Enable('Tick');
}

function PlaceRouteObstacle()
{
    local vector Direction, Target, Position;
    local float Offset;

    Target = MoveDestination;
    if (bMovingToAnchor && VSize(ProjectToSpawnHeight(MoveAnchor.Location) - MoveStart) > 60.0)
        Target = ProjectToSpawnHeight(MoveAnchor.Location);

    Direction = Target - MoveStart;
    Offset = MovePawn.CollisionRadius + 30.0;
    if (VSize(Direction) < Offset)
        return;

    Position = MoveStart + Normal(Direction) * Offset;
    RouteObstacle = Spawn(class'LLMLANRouteObstacle', self,, Position);
    if (RouteObstacle != None)
        RouteObstacle.SetCollision(true, true, true);
}

function Timer()
{
    if (bScanAnimating)
    {
        if (Bot == None || MovePawn == None || Bot.Pawn != MovePawn
            || !class'Pawn'.static.checkConscious(MovePawn))
        {
            FinishProbeMovement("stale");
            return;
        }
        if (Level.TimeSeconds >= ScanSampleTime)
        {
            bScanAnimating = false;
            ReadOptiwandView(Optiwand(MovePawn.GetActiveItem()));
        }
        return;
    }
    if (bEquipCheckPending)
    {
        CheckEquipment();
        return;
    }
    if (bSnapshotScheduled)
    {
        bSnapshotScheduled = false;
        SendSpawnSnapshot();
    }
}

function EquipmentSlot VIPSlot(bool Arrest)
{
    if (Arrest)
        return EquipmentSlot.Slot_Cuffs;
    return EquipmentSlot.Slot_Toolkit;
}

function bool CanUseVIPAction(bool Arrest)
{
    local SwatPlayer Player;

    Player = SwatPlayer(MovePawn);
    if (Player == None || Bot == None || Bot.Pawn != Player || SeenVIP == None
        || !SeenVIP.IsTheVIP() || SeenVIP.Controller == None
        || !class'Pawn'.static.checkConscious(Player)
        || VSize(SeenVIP.Location - Player.Location) > 85.0 || !Player.LineOfSightTo(SeenVIP)
        || Player.GetEquipmentAtSlot(VIPSlot(Arrest)) == None)
        return false;
    if (Arrest)
        return !IsTeammate(SeenVIP.Controller) && SeenVIP.CanBeArrestedNow();
    return IsTeammate(SeenVIP.Controller) && SeenVIP.IsArrested() && SeenVIP.CanBeUnarrestedNow();
}

function AdvanceVIPAction()
{
    local HandheldEquipment Item;
    local bool Arrest;

    Arrest = VIPAction == "ARREST_VIP";
    if (SeenVIP != None && SeenVIP.IsTheVIP() && SeenVIP.IsArrested() == Arrest)
    {
        if (Arrest)
            FinishProbeMovement("vip_arrested");
        else
            FinishProbeMovement("vip_freed");
        return;
    }
    if (SeenVIP == None || SeenVIP.Controller == None || Level.TimeSeconds >= MoveDeadline
        || VSize(SeenVIP.Location - MovePawn.Location) > 85.0 || !MovePawn.LineOfSightTo(SeenVIP))
    {
        FinishProbeMovement("vip_not_confirmed");
        return;
    }
    if (!bVIPRequested)
    {
        if (!CanUseVIPAction(Arrest))
        {
            FinishProbeMovement("vip_stale");
            return;
        }
        Item = MovePawn.GetActiveItem();
        if (Item != None && Item.GetSlot() == VIPSlot(Arrest) && Item.IsIdle())
        {
            bVIPRequested = true;
            SwatPlayer(MovePawn).ServerRequestQualify(SeenVIP);
        }
    }
}

function bool IsFoodwall()
{
    return InStr(Caps(Level.GetLocalURL()), "MP-FOODWALL") >= 0;
}

function bool IsStairDiagnostic()
{
    return LLMLANProbeGameInfo(Level.Game) != None && LLMLANProbeGameInfo(Level.Game).bStairDiagnostic
        && DecisionNumber <= 4 && NetPlayer(MovePawn) != None && NetPlayer(MovePawn).IsTheVIP();
}

function OfferStairTransition(out string Prompt, out string Context)
{
    local SwatDoor Door;
    local string CurrentZone;
    local vector Side, Floor, Normal;

    StairTarget = "";
    if (!IsFoodwall())
        return;
    CurrentZone = ResolveLandmarkZone(MovePawn, MovePawn);
    if (IsStairDiagnostic())
        log("SwatAI_LLM: stair diagnostic zone=" $ CurrentZone $ " position=" $ MovePawn.Location);
    if (CurrentZone == "HALLWAYLEVEL2")
        StairTarget = "STAIRWELL";
    else if (CurrentZone == "STAIRWELL")
        StairTarget = "HALLWAYLEVEL2";
    else
        return;

    foreach AllActors(class'SwatDoor', Door)
    {
        if (ZoneID(Door.LeftRoomName) != StairTarget && ZoneID(Door.RightRoomName) != StairTarget)
            continue;
        Side = Vector(Door.Rotation) * 55.0;
        StairGoal = Door.Location + Side;
        if (Door.PointIsToMyLeft(StairGoal) != (ZoneID(Door.LeftRoomName) == StairTarget))
            StairGoal = Door.Location - Side;
        if (MovePawn.Trace(Floor, Normal, StairGoal - vect(0,0,120), StairGoal + vect(0,0,90), false) == None)
            continue;
        StairGoal.Z = Floor.Z + MovePawn.CollisionHeight + 2.0;
        if (FindExtractionStep(StairGoal, true) != None || MovePawn.IsLocationReachable(StairGoal))
        {
            if (IsStairDiagnostic()) log("SwatAI_LLM: stair diagnostic route offered via " $ Door.Name $ " to " $ StairGoal);
            Prompt = Prompt $ ", TAKE_STAIRS";
            Context = Context $ " TAKE_STAIRS follows the open stair passage to " $ StairTarget $ ".";
            return;
        }
    }
    if (IsStairDiagnostic()) log("SwatAI_LLM: stair diagnostic no route to " $ StairTarget);
    StairTarget = "";
}

function bool SetStairWaypoint()
{
    local NavigationPoint Point;

    if (MovePawn.IsLocationReachable(StairGoal))
    {
        MoveDestination = StairGoal;
        return true;
    }
    Point = FindExtractionStep(StairGoal, true);
    if (Point == None)
        return false;
    MoveDestination = Point.Location;
    return true;
}

function NavigationPoint FindExtractionStep(vector Goal, optional bool AllowStairs)
{
    local array<NavigationPoint> Queue, ExtractionFirstSteps;
    local NavigationPoint Node, Start, Next;
    local ReachSpec Link;
    local int I, J, K;
    local float Distance, Best;
    local vector Point, NextPoint;

    Best = 360.0;
    for (Node = Level.NavigationPointList; Node != None; Node = Node.NextNavigationPoint)
    {
        Point = Node.Location;
        if (!AllowStairs)
            Point.Z = MovePawn.Location.Z;
        Distance = VSize(Point - MovePawn.Location);
        if (!Node.bBlocked && Distance < Best && Abs(Node.Location.Z - Point.Z) <= 40.0
            && MovePawn.IsLocationReachable(Point))
        {
            Start = Node;
            Best = Distance;
        }
    }
    if (Start == None)
        return None;

    Queue[0] = Start;
    ExtractionFirstSteps[0] = Start;
    for (I = 0; I < Queue.Length && I < 128; ++I)
    {
        Node = Queue[I];
        Point = Node.Location;
        if (!AllowStairs)
            Point.Z = MovePawn.Location.Z;
        if (VSize(Node.Location - Goal) < (280.0 - 190.0 * int(AllowStairs)) && MovePawn.FastTrace(Goal, Point)
            && (I > 0 || VSize(Point - MovePawn.Location) > 12.0))
        {
            if (I == 0 || VSize((Start.Location - MovePawn.Location) * vect(1,1,0)) > 12.0)
                return Start;
            return ExtractionFirstSteps[I];
        }
        for (J = 0; J < Node.PathList.Length; ++J)
        {
            Link = Node.PathList[J];
            if (Link == None || Link.End == None || Link.bPruned != 0
                || Link.CollisionRadius < int(MovePawn.CollisionRadius)
                || Link.CollisionHeight < int(MovePawn.CollisionHeight))
                continue;
            Next = Link.End;
            NextPoint = Next.Location;
            if (!AllowStairs)
                NextPoint.Z = Point.Z;
            if (Next.bBlocked || (!AllowStairs && Abs(Next.Location.Z - Point.Z) > 40.0)
                || !MovePawn.FastTrace(NextPoint, Point))
                continue;
            for (K = 0; K < Queue.Length; ++K)
                if (Queue[K] == Next)
                    break;
            if (K == Queue.Length)
            {
                Queue[K] = Next;
                // Keep the first edge so the bot follows the connected route.
                if (I == 0)
                    ExtractionFirstSteps[K] = Next;
                else
                    ExtractionFirstSteps[K] = ExtractionFirstSteps[I];
            }
        }
    }
    return None;
}

function bool SetExtractionWaypoint()
{
    local Actor NextPoint;

    if (OfferedExtraction == None)
        return false;
    if (MovePawn.IsLocationReachable(OfferedExtraction.Location))
        MoveDestination = OfferedExtraction.Location;
    else
    {
        NextPoint = FindExtractionStep(OfferedExtraction.Location);
        if (NextPoint == None)
            return false;
        MoveDestination = NextPoint.Location;
        MoveDestination.Z = MovePawn.Location.Z;
        if (VSize((MoveDestination - MovePawn.Location) * vect(1,1,0)) <= 12.0)
            return false;
    }
    LastMoveProgress = Level.TimeSeconds;
    return true;
}

event Tick(float DeltaTime)
{
    local vector Delta, Before, Step, Waypoint, HitLocation, HitNormal, Extent, Direction;
    local float Distance;
    local int YawDiff, YawLimit;
    local rotator Facing;

    if (MovePawn == None || Bot == None || Bot.Pawn != MovePawn
        || !class'Pawn'.static.checkConscious(MovePawn))
    {
        FinishProbeMovement("stale");
        return;
    }

    if (VIPToolPending != "")
    {
        AdvanceVIPTool();
        return;
    }

    if (bThrowPending)
    {
        if (!bThrowStarted && ((bThrowAtVIP && !CanUseVIPFlashbang()) || (!bThrowAtVIP && !CanUseCombatTarget())))
            FinishProbeMovement("combat_stale");
        else if (!bThrowStarted && FlashbangGrenade(MovePawn.GetActiveItem()) != None
            && MovePawn.GetActiveItem().IsIdle() && SwatPlayer(MovePawn).CanThrowPrep())
        {
            if (bThrowAtVIP)
                AimAtCombatTarget(SeenVIP);
            else
                AimAtCombatTarget();
            bThrowStarted = true;
            Bot.ServerRequestThrowPrep();
        }
        else if (bThrowStarted && MovePawn.GetStateName() == 'Throwing')
        {
            Bot.ServerEndThrow(0.0);
            FinishProbeMovement("flashbang_release_requested");
        }
        else if (Level.TimeSeconds >= MoveDeadline)
            FinishProbeMovement("throw_not_confirmed");
        return;
    }

    if (bExtractionPending && (OfferedExtraction == None || NetPlayer(MovePawn).IsArrested()))
    {
        FinishProbeMovement("extraction_interrupted");
        return;
    }

    if (bVIPPending)
    {
        AdvanceVIPAction();
        return;
    }

    if (bOpenPending)
    {
        if (ZoneDoor == None)
            FinishProbeMovement("open_stale");
        else if (ZoneDoor.IsOpen())
            FinishProbeMovement("opened");
        else if (Level.TimeSeconds >= MoveDeadline || ZoneDoor.IsLocked() || ZoneDoor.IsWedged())
            FinishProbeMovement("open_not_confirmed");
        return;
    }

    if (bUnlockPending)
    {
        AdvanceZoneUnlock();
        return;
    }

    if ((bZoneMoving && ZoneDoor == None) || ((bZoneMoving || bExtractionPending) && Level.TimeSeconds >= MoveDeadline))
    {
        FinishProbeMovement("timeout");
        return;
    }
    Before = MovePawn.Location;
    Waypoint = MoveDestination;
    if (bMovingToAnchor && MoveAnchor != None)
        Waypoint = ProjectToSpawnHeight(MoveAnchor.Location);
    Delta = Waypoint - Before;
    Distance = VSize(Delta * vect(1,1,0));
    if (Distance <= 12.0 && Abs(Delta.Z) <= 48.0)
    {
        if (bStairMoving)
        {
            if (ResolveLandmarkZone(MovePawn, MovePawn) == StairTarget)
                FinishProbeMovement("arrived");
            else if (MoveDestination == StairGoal || !SetStairWaypoint())
                FinishProbeMovement("unreachable");
        }
        else if (bZoneMoving)
            AdvanceZoneTransition();
        else if (bMovingToAnchor)
            bMovingToAnchor = false;
        else if (bInspectAtDestination)
            StartOptiwandCheck();
        else if (bExtractionPending)
        {
            if (MoveDestination == OfferedExtraction.Location)
                FinishProbeMovement("extraction_marker_reached");
            else if (!SetExtractionWaypoint())
                FinishProbeMovement("extraction_unreachable");
        }
        else
            FinishProbeMovement("reached");
        return;
    }

    if (Distance < 1.0)
    {
        FinishProbeMovement("floor_height_mismatch");
        return;
    }
    Direction = Normal(Delta * vect(1,1,0));
    Step = Direction * FMin(12.0, Distance);
    if (Level.TimeSeconds >= MoveDeadline)
    {
        FinishProbeMovement("timeout");
        return;
    }
    if (RouteObstacle != None)
    {
        Extent.X = MovePawn.CollisionRadius;
        Extent.Y = MovePawn.CollisionRadius;
        Extent.Z = MovePawn.CollisionHeight * 0.5;
        if (MovePawn.Trace(HitLocation, HitNormal, Before + Step, Before, true, Extent) == RouteObstacle)
        {
            FinishProbeMovement("obstacle_collision");
            return;
        }
    }
    if (!IsSupported(MovePawn, Before + Step))
    {
        FinishProbeMovement("no_floor");
        return;
    }
    Facing = Bot.Rotation;
    YawDiff = ((Rotator(Direction).Yaw - Facing.Yaw + 32768) & 65535) - 32768;
    YawLimit = Max(1, int(30000.0 * DeltaTime));
    Facing.Yaw = Facing.Yaw + Clamp(YawDiff, -YawLimit, YawLimit);
    Facing.Pitch = 0;
    Facing.Roll = 0;
    Bot.SetRotation(Facing);
    MovePawn.DesiredRotation = Facing;
    MovePawn.SetRotation(Facing);
    Bot.MoveAutonomous(FMin(DeltaTime, 0.05), true, false, false, false, false, false,
        DCLICK_None, Direction * MovePawn.AccelRate, rot(0,0,0));

    if (VSize(MovePawn.Location - Before) > 0.15)
        LastMoveProgress = Level.TimeSeconds;
    else if (Level.TimeSeconds - LastMoveProgress > 0.7)
        FinishProbeMovement("collision");
}

function FinishProbeMovement(string Result)
{
    local HTTP.Message Message;
    local string URL, RouteSource, ZoneOutcome;
    local vector EndPosition;

    Disable('Tick');
    bThrowPending = false;
    if (VIPToolPending != "")
    {
        ZoneOutcome = ", action " $ VIPToolPending;
        VIPToolPending = "";
    }
    SetTimer(0.0, false);
    bScanAnimating = false;
    if (bExtractionPending)
    {
        bExtractionPending = false;
        ZoneOutcome = ", action REACH_EXTRACTION";
    }
    if (bStairMoving)
    {
        ZoneOutcome = ", action TAKE_STAIRS, target_zone " $ StairTarget;
        bStairMoving = false;
    }
    EndPosition = MoveStart;
    if (MovePawn != None)
    {
        EndPosition = MovePawn.Location;
        MovePawn.Velocity = vect(0,0,0);
        MovePawn.Acceleration = vect(0,0,0);
    }
    if (bZoneMoving)
    {
        if (Result == "blocked_door")
            RememberBlockedZoneDoor(ZoneDoor);
        if (Result == "collision" || Result == "no_floor" || Result == "floor_height_mismatch")
        {
            if (Result == "collision")
            {
                LastCollisionDoor = ZoneDoor;
                LastDoorCollisionPosition = EndPosition;
            }
            ZoneReason = Result;
            Result = "unreachable";
        }
        ZoneOutcome = ", action " $ ZoneAction $ ", from_zone " $ ZoneFrom $ ", target_zone " $ ZoneTarget
            $ ", observed_zone " $ ZoneObserved $ ", duration_s " $ (Level.TimeSeconds - ZoneStarted)
            $ ", reason " $ ZoneReason;
        if (bApproachOnly && ZoneDoor != None)
            ZoneOutcome = ", action APPROACH_DOOR, door " $ ZoneDoor.Name
                $ ", duration_s " $ (Level.TimeSeconds - ZoneStarted) $ ", reason " $ ZoneReason;
        bApproachOnly = false;
        bZoneMoving = false;
    }
    if (bOpenPending)
    {
        bOpenPending = false;
        if (ZoneDoor != None)
            ZoneOutcome = ", action OPEN_DOOR, door " $ ZoneDoor.Name;
    }
    if (bUnlockPending)
    {
        if (bUnlockRequested && Bot != None && Result != "unlocked")
            Bot.ServerRequestQualifyInterrupt();
        bUnlockPending = false;
        if (ZoneDoor != None)
            ZoneOutcome = ", action UNLOCK_DOOR, door " $ ZoneDoor.Name;
    }
    if (bVIPPending)
    {
        if (bVIPRequested && Bot != None && Result != "vip_arrested" && Result != "vip_freed")
            Bot.ServerRequestQualifyInterrupt();
        bVIPPending = false;
        ZoneOutcome = ", action " $ VIPAction;
    }
    MovePawn = None;
    if (Bot == None || Client == None || Bot.PlayerReplicationInfo == None)
        return;

    if (Result == "obstacle_collision" || Result == "collision" || Result == "no_floor" || Result == "timeout")
    {
        BlockedDestination = MoveDestination;
        bAvoidBlockedDestination = true;
    }
    else if (Result == "reached")
        bAvoidBlockedDestination = false;

    if (Result == "reached" || Result == "arrived" || Result == "optiwand_observed")
    {
        if (VSize(EndPosition - MoveStart) > 40.0)
        {
            bHasPreviousMove = true;
            PreviousMoveOrigin = MoveStart;
        }
    }
    if (RecentMovement != "")
        RecentMovement = RecentMovement $ ", ";
    RecentMovement = Right(RecentMovement, 240) $ "step " $ DecisionNumber $ " " $ Result $ " at " $ EndPosition;

    if (Result == "obstacle_collision")
        Level.Game.BroadcastTeam(Bot, "Route blocked. Checking another point.", 'TeamSay');

    Message = Spawn(class'HTTP.Message');
    if (Message == None)
        return;
    bMovementReportPending = true;
    Message.AddQueryString("prompt", "Acknowledge the measured outcome of this local SWAT 4 movement test with exactly ACK.");
    Message.AddQueryString("context", "Bot " $ Bot.PlayerReplicationInfo.PlayerName
        $ ", outcome " $ Result $ ZoneOutcome $ ", start " $ MoveStart $ ", end " $ EndPosition);
    RouteSource = "nearby";
    if (MoveAnchor != None)
        RouteSource = "nav";
    URL = "http://127.0.0.1:8000/swat-command?lan_move=" $ Bot.PlayerReplicationInfo.PlayerID
        $ "&cycle=" $ DecisionNumber $ "&result=" $ Result $ "&options=" $ MoveOptions.Length $ "&distance=" $ string(int(VSize(EndPosition - MoveStart)))
        $ "&route=" $ RouteSource $ "&scan_seen=" $ OptiwandVisibleCount;
    Client.Send(Message, URL, 'POST', self, 1, false, true);
}

function OnRequestSuccess(int StatusCode, string Response, string Hostname, int Port)
{
    if (bSpawnSnapshotPending)
    {
        bSpawnSnapshotPending = false;
        if (StatusCode == 200)
            BeginProbeMovement(Response);
        else
            FinishProbeMovement("model_error");
        return;
    }
    if (bMovementReportPending)
    {
        bMovementReportPending = false;
        ScheduleDecision(1.0);
        return;
    }
    log("SwatAI_LLM: LAN model reply HTTP " $ StatusCode $ " choice=" $ Response);
    if (StatusCode == 200 && Response ~= "ACK" && IsTeammate(Requester))
        Level.Game.BroadcastTeam(Bot, "ACK", 'TeamSay');
    Requester = None;
}

function OnRequestFailure(eClientError ErrorCode, string ErrorMessage, string Hostname, int Port)
{
    Requester = None;
    bSpawnSnapshotPending = false;
    bMovementReportPending = false;
    bEquipCheckPending = false;
    bVIPPending = false;
    MovePawn = None;
    log("SwatAI_LLM: LAN model request failed: " $ ErrorMessage);
}

event Destroyed()
{
    if (RouteObstacle != None)
        RouteObstacle.Destroy();
    if (Client != None)
        Client.Destroy();
    Super.Destroyed();
}
