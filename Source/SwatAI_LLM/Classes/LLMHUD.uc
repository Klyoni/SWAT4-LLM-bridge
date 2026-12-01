class LLMHUD extends SwatGame.SwatHUD;

var string AssistantMessage;
var float AssistantMessageExpires;
var bool bAssistantMessageDrawn;

function ShowAssistantMessage(string Text)
{
    AssistantMessage = Text;
    AssistantMessageExpires = Level.TimeSeconds + 12.0;
    bAssistantMessageDrawn = false;
}

function PostRender(Canvas C)
{
    local font PreviousFont;
    local color PreviousColor;
    local float PreviousX, PreviousY, PreviousClipX;

    Super.PostRender(C);

    if (AssistantMessage == "" || Level.TimeSeconds >= AssistantMessageExpires)
    {
        return;
    }

    PreviousFont = C.Font;
    PreviousColor = C.DrawColor;
    PreviousX = C.CurX;
    PreviousY = C.CurY;
    PreviousClipX = C.ClipX;

    C.Font = GetConsoleFont(C);
    C.SetDrawColor(255, 255, 255, 255);
    C.ClipX = C.SizeX * 0.92;
    C.SetPos(C.SizeX * 0.08, C.SizeY * 0.72);
    C.DrawText(AssistantMessage, false);

    C.Font = PreviousFont;
    C.DrawColor = PreviousColor;
    C.ClipX = PreviousClipX;
    C.SetPos(PreviousX, PreviousY);

    if (!bAssistantMessageDrawn)
    {
        bAssistantMessageDrawn = true;
        log("SwatAI_LLM: Assistant message drawn (" $ Len(AssistantMessage) $ " characters).");
    }
}
