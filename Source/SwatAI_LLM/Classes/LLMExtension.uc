class LLMExtension extends Julia.Extension
    implements HTTP.ClientOwner;

import enum eClientError from HTTP.Client;

const MAX_PROMPT_LENGTH = 300;

var HTTP.Client Client;
var PlayerController PendingPlayer;

private function DisplayPlayerMessage(PlayerController Recipient, string Text)
{
    if (Recipient == None)
    {
        return;
    }

    if (LLMHUD(Recipient.myHUD) != None)
    {
        LLMHUD(Recipient.myHUD).ShowAssistantMessage(Text);
    }
    else
    {
        Recipient.ClientMessage(Text, 'Caption');
    }
}

public function PreBeginPlay()
{
    // Allow Julia extensions to run in a local single-player mission.
    Super(SwatMutator).PreBeginPlay();
    self.Disable('Tick');

    if ((Level.NetMode == NM_Standalone || Level.NetMode == NM_ListenServer || Level.NetMode == NM_DedicatedServer)
        && Level.Game != None && SwatGameInfo(Level.Game) != None && self.Enabled)
    {
        return;
    }

    self.Destroy();
}

public function BeginPlay()
{
    if (Level.NetMode == NM_Standalone)
    {
        Super(SwatMutator).BeginPlay();
    }
    else
    {
        Super.BeginPlay();
    }
    self.Client = Spawn(class'HTTP.Client');
    log("SwatAI_LLM: HTTP client ready for local bridge requests.");
}

public function RequestAdvice(string Prompt, PlayerController PlayerController)
{
    local HTTP.Message Message;

    if (PlayerController == None)
    {
        return;
    }

    Prompt = class'Utils.StringUtils'.static.Strip(Prompt);
    if (Prompt == "")
    {
        self.DisplayPlayerMessage(PlayerController, "Use: say !llm <question>");
        return;
    }

    if (Len(Prompt) > class'LLMExtension'.const.MAX_PROMPT_LENGTH)
    {
        self.DisplayPlayerMessage(PlayerController, "Question too long. Keep it under 300 characters.");
        return;
    }

    if (self.Client == None)
    {
        self.DisplayPlayerMessage(PlayerController, "Local assistant HTTP client is unavailable.");
        return;
    }

    if (self.PendingPlayer != None)
    {
        self.DisplayPlayerMessage(PlayerController, "The local assistant is answering another question. Try again shortly.");
        return;
    }

    self.PendingPlayer = PlayerController;
    Message = Spawn(class'HTTP.Message');
    Message.AddQueryString("prompt", Prompt);
    Message.AddQueryString("context", "SWAT 4 single-player mission. No live mission telemetry is connected yet. Give brief, safe tactical advice; do not claim to control officers.");

    log("SwatAI_LLM: Sending an in-game question to the local bridge.");
    self.Client.Send(Message, "http://127.0.0.1:8000/swat-command", 'POST', self, 1, false, true);
}

public function OnRequestSuccess(int StatusCode, string Response, string Hostname, int Port)
{
    local PlayerController PlayerController;

    log("SwatAI_LLM: HTTP response status=" $ StatusCode $ ", characters=" $ Len(Response) $ ".");
    PlayerController = self.PendingPlayer;
    self.PendingPlayer = None;

    if (PlayerController == None)
    {
        return;
    }

    if (StatusCode != 200 || Response == "")
    {
        self.DisplayPlayerMessage(PlayerController, "Local assistant returned an empty or invalid response.");
        log("SwatAI_LLM: Bridge returned HTTP " $ StatusCode $ ".");
        return;
    }

    self.DisplayPlayerMessage(PlayerController, "Gemma: " $ Left(Response, 450));
    log("SwatAI_LLM: Local assistant response received.");
}

public function OnRequestFailure(eClientError ErrorCode, string ErrorMessage, string Hostname, int Port)
{
    if (self.PendingPlayer != None)
    {
        self.DisplayPlayerMessage(self.PendingPlayer, "Could not reach the local assistant bridge. Check that StartLLMBridge is running.");
        self.PendingPlayer = None;
    }

    log("SwatAI_LLM: HTTP request failed: " $ ErrorMessage);
}

event Destroyed()
{
    if (self.Client != None)
    {
        self.Client.Destroy();
        self.Client = None;
    }

    self.PendingPlayer = None;
    Super.Destroyed();
}

defaultproperties
{
    Title="SwatAI_LLM"
    Version="0.4"
    Enabled=true
}

