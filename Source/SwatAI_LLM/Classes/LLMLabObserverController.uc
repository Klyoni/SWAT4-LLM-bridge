class LLMLabObserverController extends SwatGame.SwatGamePlayerController;

replication
{
    reliable if (Role == ROLE_Authority)
        ClientStartLabCamera;
}

function StartLabCamera()
{
    EnterLabCamera();
    ClientStartLabCamera();
}

simulated function ClientStartLabCamera()
{
    EnterLabCamera();
}

simulated function EnterLabCamera()
{
    SetViewTarget(self);
    SetCollision(false, false, false);
    bCollideWorld = false;
    GotoState('LabFreeCamera');
}

state LabFreeCamera extends BaseSpectating
{
    exec function Fire() {}
    exec function AltFire(optional float F) {}
}

defaultproperties
{
    SpectateSpeed=600.0
}
