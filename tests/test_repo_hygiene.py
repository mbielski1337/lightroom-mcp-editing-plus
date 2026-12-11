import ast
import io
import os
import re
import tokenize
import unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLUGIN_DIR = os.path.join(REPO, "plugin", "LightroomMcpEditingPlus.lrplugin")
SERVER_DIR = os.path.join(REPO, "server")
TEXT_SUFFIXES = (".py", ".lua", ".md", ".json")
SKIP_DIRS = {".git", "__pycache__"}

EM_DASH = chr(0x2014)
EN_DASH = chr(0x2013)

LUA_MODULES = {
    "Info", "Init", "Shutdown", "ShutdownPlugin", "Disable", "InfoProvider", "MenuStatus", "MenuRestart",
    "Constants", "Settings", "Log", "Json", "Errors", "Token", "Server", "Capabilities", "Photos", "View",
    "SafeCopy", "Whitelist", "Safety", "Feedback", "DevelopAction", "CmdRead", "CmdWrite", "CmdPreset",
    "CmdEnhance", "CmdDevelopTools", "CmdLibrary", "CmdPreview", "CmdView", "CmdMasks", "MaskGeometry",
}

SECTION4_SUBSTRINGS = [
    "deleteMask", "resetMasking", "deleteMaskTool", "deleteAllEmptyMasks", "deletePointColorSwatch",
    "removeFromCatalog", "deletePhotos", "LrFileUtils.delete", "moveToTrash",
]
SECTION4_PATTERNS = [
    r"replaceMasks\s*=\s*true",
    r"LrDevelopController\s*\.\s*reset\w*",
    r"(?<![A-Za-z0-9_])(resetAllDevelopAdjustments|resetToDefault|resetBrushing|resetGradient|resetCircularGradient)",
]

FORBIDDEN_CALLS = [
    "LrSelection.removeFromCatalog", "LrFileUtils.delete", "LrFileUtils.moveToTrash", ":delete", ":removePhotos",
    ":removeAllPhotos", "deleteDevelopSnapshot", "deleteSmartPreview", "deleteAllEmptyMasks", "deleteMask",
    "deleteMaskTool", "deleteSelectedSpot", "deleteSelectedVariation", "deletePointColorSwatch", "removeKeyword",
    "os.remove", "os.rename", "os.execute", "io.popen", "loadstring", "load", "dofile", "setfenv",
    "LrStringUtils.encodeBase64", "catalog:updateAISettings", "recordDevelopHistory",
    "catalog:applyDevelopSettings", "catalog:applyDevelopPreset", "catalog:pasteSettings", "editInPhotoshop",
    "toggleEnhance", "goToDevelopGraduatedFilter", "goToDevelopRadialFilter", "LrDevelopController.increment",
    "LrDevelopController.decrement", "addKeyword", "applyMetadataPreset", "detectDistractingPeople",
    "applyRemovalOnDetectedDistractingPeople",
]
FORBIDDEN_PATTERNS = [
    (r"(?<![A-Za-z0-9_])LrHttp\s*\.", "LrHttp"),
    (r"(?<![A-Za-z0-9_])LrShell\s*\.", "LrShell"),
    (r"(?<![A-Za-z0-9_])LrUndo\s*\.", "LrUndo"),
    (r"(?<![A-Za-z0-9_])LrUUID(?![A-Za-z0-9_])", "LrUUID"),
    (r"import\s*\(?\s*[\"'](LrHttp|LrShell|LrUndo|LrUUID)[\"']", "forbidden import"),
    (r"LrDevelopController\s*\.\s*reset\w*\s*\(", "reset call"),
    (r"quickDevelop(?!CropAspect)\w*\s*\(", "quickDevelop call other than quickDevelopCropAspect"),
    (r"setRawMetadata\s*\(\s*(?![\"']copyName[\"'])", "setRawMetadata with a key other than copyName"),
]

RESTRICTED_CALLS = {
    "updateAISettings": ("CmdMasks.lua", "CmdPreset.lua"),
    "createNewMask": ("CmdMasks.lua",),
    "addToCurrentMask": ("CmdMasks.lua",),
    "subtractFromCurrentMask": ("CmdMasks.lua",),
    "intersectWithCurrentMask": ("CmdMasks.lua",),
    "invertMask": ("CmdMasks.lua",),
    "goToMasking": ("CmdMasks.lua", "MaskGeometry.lua"),
    "selectMask": ("CmdMasks.lua", "MaskGeometry.lua"),
    "addPointColorSwatch": ("CmdDevelopTools.lua",),
    "updateSelectedPointColorSwatch": ("CmdDevelopTools.lua",),
    "selectPointColorSwatch": ("CmdDevelopTools.lua",),
    "LrTasks.execute": ("Token.lua",),
}

PYTHON_SERVER_FORBIDDEN = [
    (r"shell\s*=\s*True", "shell=True"),
    (r"rmtree", "rmtree"),
    (r"(?<![A-Za-z0-9_])os\.system\s*\(", "os.system"),
    (r"(?<![A-Za-z0-9_])os\.popen\s*\(", "os.popen"),
    (r"(?<![A-Za-z0-9_.])eval\s*\(", "eval"),
    (r"(?<![A-Za-z0-9_.])exec\s*\(", "exec"),
    (r"import\s+pickle|from\s+pickle", "pickle"),
    (r"urllib|http\.client|import\s+requests|import\s+ssl|smtplib", "network module"),
]


def repo_files(suffixes=None):
    found = []
    for root, dirs, names in os.walk(REPO):
        dirs[:] = sorted(name for name in dirs if name not in SKIP_DIRS)
        for name in sorted(names):
            if suffixes is None:
                if name.endswith(TEXT_SUFFIXES) or name == ".gitignore":
                    found.append(os.path.join(root, name))
            elif name.endswith(suffixes):
                found.append(os.path.join(root, name))
    return found


def read_text(path):
    with open(path, "rb") as handle:
        return handle.read().decode("utf-8", errors="replace")


def relative(path):
    return os.path.relpath(path, REPO)


def call_pattern(name):
    if name.startswith(":"):
        return re.compile(re.escape(name) + r"\s*\(")
    return re.compile(r"(?<![A-Za-z0-9_])" + re.escape(name) + r"\s*\(")


def hits(text, pattern):
    lines = []
    for number, line in enumerate(text.splitlines(), 1):
        if pattern.search(line):
            lines.append(number)
    return lines


class TypographyTests(unittest.TestCase):
    def test_no_long_dashes(self):
        problems = []
        for path in repo_files():
            text = read_text(path)
            for number, line in enumerate(text.splitlines(), 1):
                if EM_DASH in line or EN_DASH in line:
                    problems.append("%s:%d" % (relative(path), number))
        self.assertEqual(problems, [], "long dash characters found")

    def test_no_home_paths(self):
        pattern = re.compile(r"/Users/(?!x/)[A-Za-z0-9._-]+")
        problems = []
        for path in repo_files():
            for number in hits(read_text(path), pattern):
                problems.append("%s:%d" % (relative(path), number))
        self.assertEqual(problems, [], "absolute home paths found")


class VersionTests(unittest.TestCase):
    def test_versions_match(self):
        init_text = read_text(os.path.join(SERVER_DIR, "lrmep", "__init__.py"))
        match = re.search(r"VERSION\s*=\s*\"([0-9.]+)\"", init_text)
        self.assertIsNotNone(match, "no VERSION in server/lrmep/__init__.py")
        self.assertEqual(match.group(1), "1.0.0")
        constants = os.path.join(PLUGIN_DIR, "Constants.lua")
        if not os.path.isfile(constants):
            self.fail("plugin Constants.lua is missing")
        displays = re.findall(r"display\s*=\s*[\"']([^\"']+)[\"']", read_text(constants))
        self.assertTrue(displays, "no VERSION display in Constants.lua")
        self.assertTrue(all(value == "1.0.0" for value in displays), displays)
        info_text = read_text(os.path.join(PLUGIN_DIR, "Info.lua"))
        block = re.search(r"VERSION\s*=\s*\{([^}]*)\}", info_text)
        self.assertIsNotNone(block, "no VERSION table in Info.lua")
        parts = []
        for field in ("major", "minor", "revision"):
            found = re.search(field + r"\s*=\s*([0-9]+)", block.group(1))
            self.assertIsNotNone(found, "Info.lua VERSION lacks " + field)
            parts.append(found.group(1))
        self.assertEqual(".".join(parts), "1.0.0")


class PluginStructureTests(unittest.TestCase):
    def lua_files(self):
        if not os.path.isdir(PLUGIN_DIR):
            self.fail("plugin folder is missing")
        return [os.path.join(PLUGIN_DIR, name) for name in sorted(os.listdir(PLUGIN_DIR)) if name.endswith(".lua")]

    def test_info_references_exist(self):
        info_text = read_text(os.path.join(PLUGIN_DIR, "Info.lua"))
        referenced = re.findall(r"[\"']([A-Za-z0-9_]+\.lua)[\"']", info_text)
        self.assertTrue(referenced, "Info.lua names no Lua files")
        missing = [name for name in referenced if not os.path.isfile(os.path.join(PLUGIN_DIR, name))]
        self.assertEqual(missing, [], "files named in Info.lua are missing")

    def test_requires_are_known(self):
        pattern = re.compile(r"(?<![A-Za-z0-9_.:])require\s*\(?\s*[\"']([^\"']+)[\"']")
        problems = []
        for path in self.lua_files():
            for module in pattern.findall(read_text(path)):
                name = module[:-4] if module.endswith(".lua") else module
                if name not in LUA_MODULES:
                    problems.append("%s requires %s" % (relative(path), module))
        self.assertEqual(problems, [])

    def test_no_lua_comments(self):
        problems = []
        for path in self.lua_files():
            for number, line in enumerate(read_text(path).splitlines(), 1):
                if line.strip().startswith("--"):
                    problems.append("%s:%d" % (relative(path), number))
        self.assertEqual(problems, [], "Lua comment lines found")

    def test_section4_deletion_names(self):
        problems = []
        for path in self.lua_files():
            text = read_text(path)
            for name in SECTION4_SUBSTRINGS:
                for number, line in enumerate(text.splitlines(), 1):
                    if name in line:
                        problems.append("%s:%d %s" % (relative(path), number, name))
            for raw in SECTION4_PATTERNS:
                for number in hits(text, re.compile(raw)):
                    problems.append("%s:%d %s" % (relative(path), number, raw))
        self.assertEqual(problems, [])

    def test_forbidden_calls(self):
        problems = []
        for path in self.lua_files():
            text = read_text(path)
            for name in FORBIDDEN_CALLS:
                for number in hits(text, call_pattern(name)):
                    problems.append("%s:%d %s" % (relative(path), number, name))
            for raw, label in FORBIDDEN_PATTERNS:
                for number in hits(text, re.compile(raw)):
                    problems.append("%s:%d %s" % (relative(path), number, label))
        self.assertEqual(problems, [])

    def test_restricted_calls(self):
        problems = []
        for path in self.lua_files():
            text = read_text(path)
            base = os.path.basename(path)
            for name, allowed in RESTRICTED_CALLS.items():
                if base in allowed:
                    continue
                for number in hits(text, call_pattern(name)):
                    problems.append("%s:%d %s" % (relative(path), number, name))
        self.assertEqual(problems, [])

    def test_paste_settings_never_true(self):
        pattern = re.compile(r"pasteSettings\s*\(([^)]*)\)")
        problems = []
        for path in self.lua_files():
            for number, line in enumerate(read_text(path).splitlines(), 1):
                for arguments in pattern.findall(line):
                    if "true" in arguments:
                        problems.append("%s:%d" % (relative(path), number))
        self.assertEqual(problems, [])


class PythonRulesTests(unittest.TestCase):
    def test_no_python_comments_or_docstrings(self):
        problems = []
        for path in repo_files((".py",)):
            text = read_text(path)
            for token in tokenize.generate_tokens(io.StringIO(text).readline):
                if token.type == tokenize.COMMENT:
                    problems.append("%s:%d comment" % (relative(path), token.start[0]))
            tree = ast.parse(text)
            nodes = [tree] + [node for node in ast.walk(tree)
                              if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))]
            for node in nodes:
                if ast.get_docstring(node) is not None:
                    problems.append("%s:%d docstring" % (relative(path), getattr(node, "lineno", 1)))
        self.assertEqual(problems, [])

    def test_server_forbidden_constructs(self):
        problems = []
        for path in repo_files((".py",)):
            if not path.startswith(SERVER_DIR + os.sep):
                continue
            text = read_text(path)
            for raw, label in PYTHON_SERVER_FORBIDDEN:
                for number in hits(text, re.compile(raw)):
                    problems.append("%s:%d %s" % (relative(path), number, label))
        self.assertEqual(problems, [])

    def test_subprocess_only_sips(self):
        for path in repo_files((".py",)):
            if not path.startswith(SERVER_DIR + os.sep):
                continue
            text = read_text(path)
            if "subprocess" in text:
                self.assertEqual(os.path.basename(path), "imaging.py", relative(path))
                self.assertIn('SIPS = "/usr/bin/sips"', text)


if __name__ == "__main__":
    unittest.main()
