import unittest

from main import log_layout_connectivity, parse_layout_edges


UPSTAIRS = "[HallwayLevel2 / LivingRoom] [LivingRoom / Bedroom] [Bedroom / Bathroom]"
DOWNSTAIRS = "[HallwayLevel1 / Kitchen] [BackHallway / Kitchen] [BackHallway / Stairwell]"


class LayoutTest(unittest.TestCase):
    def check_layout(self, layout, expected, level):
        edges = parse_layout_edges(layout)
        with self.assertLogs("uvicorn.error", level=level) as logs:
            log_layout_connectivity("3", layout, edges)
        self.assertEqual(logs.output, expected)
        print("\n" + "\n".join(logs.output), flush=True)

    def test_connected(self):
        self.check_layout(UPSTAIRS, [
            "INFO:uvicorn.error:LAN layout participant=3 rooms=4 edges=3 components=1",
            "INFO:uvicorn.error:LAN layout component participant=3 #1: BATHROOM, BEDROOM, HALLWAYLEVEL2, LIVINGROOM",
        ], "INFO")

    def test_two_components(self):
        self.check_layout(UPSTAIRS + " " + DOWNSTAIRS, [
            "WARNING:uvicorn.error:LAN layout participant=3 rooms=8 edges=6 components=2 DISCONNECTED",
            "WARNING:uvicorn.error:LAN layout component participant=3 #1: BACKHALLWAY, HALLWAYLEVEL1, KITCHEN, STAIRWELL DISCONNECTED",
            "WARNING:uvicorn.error:LAN layout component participant=3 #2: BATHROOM, BEDROOM, HALLWAYLEVEL2, LIVINGROOM DISCONNECTED",
        ], "WARNING")


if __name__ == "__main__":
    unittest.main()
