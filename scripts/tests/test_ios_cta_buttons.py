"""Host-side checks for the identifiers used by device acceptance tests."""

from pathlib import Path
import re
import unittest


HOST = Path(__file__).resolve().parents[2] / "iOS/AngelLive/AngelLive"
PLUGINS = "Views/Setting/PluginManagement"


class IOSButtonContractTests(unittest.TestCase):
    def test_action_identifiers(self):
        actions = {
            "AdaptivePlatformView": ["platform.empty.add"],
            "Views/FavoriteView": ["favorite.sync.check"],
            "Common/Components/ErrorView": ["error.retry"],
            "Views/UIKit/ViewControllers/RoomListViewController": ["rooms.empty.retry"],
            "Views/Vod/VodWorkDetailView": ["vod.detail.retry"],
            f"{PLUGINS}/PluginManagementComponents": ["plugins.empty.add"],
            f"{PLUGINS}/PluginManagementStatusCard": ["plugins.updateAll"],
            f"{PLUGINS}/PluginSourceAddView": [
                "source.add.submit", "source.direct.play", "source.direct.save",
            ],
        }
        for path, expected in actions.items():
            source = (HOST / f"{path}.swift").read_text(encoding="utf-8")
            identifiers = re.findall(r'\.accessibilityIdentifier\("([^"]+)"\)', source)
            for identifier in expected:
                with self.subTest(action=identifier):
                    self.assertEqual(identifiers.count(identifier), 1)

    def test_retry_is_unavailable_while_loading(self):
        for path in ("Common/Components/ErrorView", "Views/UIKit/ViewControllers/RoomListViewController"):
            with self.subTest(view=path):
                source = (HOST / f"{path}.swift").read_text(encoding="utf-8")
                self.assertRegex(source, r'isLoading:\s*isRetrying\)\)\s*\.disabled\(isRetrying\)')
                self.assertIn('.accessibilityLabel(isRetrying ? "正在加载" : "重试")', source)
