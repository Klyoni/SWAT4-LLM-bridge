# SWAT 4 Gemma LAN

Experimental mod for **SWAT 4: The Stetchkov Syndicate (GOG, Windows)**. A local Gemma model controls four server-side bots on MP-Foodwall. The game executes supported actions and reports their outcomes to the local bridge.

## Installation

1. Install the GOG expansion and Python 3 with the Windows Python launcher. Open Bionic, enable its local API at 127.0.0.1:1235, and make google/gemma-4-12b-qat available.
2. The compatible HTTP.u, Julia.u and Utils.u packages are bundled. The installer verifies their SHA-256 checksums and installs them in the isolated test copy of the game.
3. Extract this archive to a writable folder and run Install.bat. Enter the game folder containing Content and ContentExpansion. The installer copies those folders to Optiwand-Lab and registers the mod locally. Allow space for a second copy of the game.
4. Close other local bridges using port 8000, then run Start.bat. The launcher starts a dedicated server, a test client and the local bridge. The launcher selects VIP Escort with a spectator client.
5. Open http://127.0.0.1:8000/lan-monitor to follow model input, choices and outcomes. At the end, close the client and type exit in the dedicated server console if it stays in the tray. Match-* folders contain logs.

## Final status

This project is closed and the prototype is provided as is. Local runs confirmed four separate bot contexts, equipment selection, observer mode, Optiwand reports, and opening and crossing a door. The final distribution itself has not been exercised end to end.

A complete autonomous VIP match was not achieved. Bots can wait or repeat local steps, even on the same floor. In the last focused test, the VIP was placed in HallwayLevel2, but the game code found no route to Stairwell and never offered TAKE_STAIRS. The map graph also contains inferred links for the exterior staircase without a corresponding movement action. Combat and VIP capture or rescue actions remain experimental.

## Contributing

Source/SwatAI_LLM contains the UnrealScript sources for use with the expansion SDK and matching runtime dependencies. Bridge contains the FastAPI adapter and monitor. The package and source correspond to the same preview build. Useful reports include the map, expected action, actual result and the relevant lines from the match logs. Remove machine paths and personal data before sharing logs.

The archive requires your own copy of the game. The bundled HTTP, Julia and Utils runtimes are authored by Sergei Khoroshilov. Their MIT license texts are in ThirdParty/.


