import std/[unittest, os, options, json, strutils, tempfiles]
import std/times except `$`
import pkg/results
import ../src/moepkg/[backup, buffer, config, path_key]

when defined(posix):
  import std/posix

  var RLIMIT_FSIZE {.importc, header: "<sys/resource.h>".}: cint

let TestBackupDir = getTempDir() / "moe_test_backup"

proc cleanupTestDir() =
  if dirExists(TestBackupDir):
    removeDir(TestBackupDir)

proc createTestConfig(
    backupDir: Option[string] = some(TestBackupDir), dirToExclude: seq[string] = @[]
): AutoBackupConfig =
  AutoBackupConfig(
    enable: true,
    backupDir: backupDir,
    idleTime: 1,
    interval: 1,
    dirToExclude: dirToExclude,
  )

suite "backup - expandBackupDir":
  test "Expand ~ to home directory":
    let result = expandBackupDir("~")
    check result == getHomeDir()

  test "Expand ~/path to home directory + path":
    let result = expandBackupDir("~/test/path")
    check result == getHomeDir() / "test/path"

  test "Return path unchanged if no ~":
    let result = expandBackupDir("/absolute/path")
    check result == "/absolute/path"

  test "Do not expand ~user (only ~ and ~/)":
    let result = expandBackupDir("~username/path")
    check result == "~username/path"

suite "backup - getBaseBackupDir":
  test "Return default backup dir when config has no backupDir":
    let config = AutoBackupConfig(
      enable: true, backupDir: none(string), idleTime: 1, interval: 1, dirToExclude: @[]
    )
    let result = getBaseBackupDir(config)
    check result == expandBackupDir(DefaultBackupDir)

  test "Return configured backupDir when set":
    let config = createTestConfig(some("/custom/backup/dir"))
    let result = getBaseBackupDir(config)
    check result == "/custom/backup/dir"

  test "Expand ~ in configured backupDir":
    let config = createTestConfig(some("~/my/backups"))
    let result = getBaseBackupDir(config)
    check result == getHomeDir() / "my/backups"

suite "backup - validateBackupFileName":
  test "Valid datetime filename":
    check validateBackupFileName("2025-01-15T10:30:45+09:00") == true

  test "Valid datetime filename with negative timezone":
    check validateBackupFileName("2025-01-15T10:30:45-05:00") == true

  test "Valid datetime filename with UTC":
    check validateBackupFileName("2025-01-15T10:30:45+00:00") == true

  test "Invalid filename - random string":
    check validateBackupFileName("not-a-date") == false

  test "Invalid filename - missing timezone":
    check validateBackupFileName("2025-01-15T10:30:45") == false

  test "Invalid filename - empty string":
    check validateBackupFileName("") == false

  test "Invalid filename - backup.json":
    check validateBackupFileName("backup.json") == false

suite "backup - getBackupFilesInDir":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Return empty seq for non-existent directory":
    let result = getBackupFilesInDir("/nonexistent/dir")
    check result.len == 0

  test "Return empty seq for empty directory":
    let result = getBackupFilesInDir(TestBackupDir)
    check result.len == 0

  test "Return backup files with valid datetime names":
    # Create valid backup files
    writeFile(TestBackupDir / "2025-01-15T10:30:45+09:00", "content1")
    writeFile(TestBackupDir / "2025-01-16T11:00:00+09:00", "content2")
    # Create invalid file (should be ignored)
    writeFile(TestBackupDir / "backup.json", "{}")
    writeFile(TestBackupDir / "invalid.txt", "invalid")

    let result = getBackupFilesInDir(TestBackupDir)
    check result.len == 2
    check "2025-01-15T10:30:45+09:00" in result
    check "2025-01-16T11:00:00+09:00" in result

  test "Return empty seq for empty path":
    let result = getBackupFilesInDir("")
    check result.len == 0

suite "backup - getBackupDirForSource and getBackupFiles":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Return empty string when base backup dir doesn't exist":
    cleanupTestDir()
    let result = getBackupDirForSource("/nonexistent", fullName("/some/file.txt").get)
    check result == ""

  test "Return empty string when no matching backup exists":
    let result = getBackupDirForSource(TestBackupDir, fullName("/some/file.txt").get)
    check result == ""

  test "Find existing backup directory for source file":
    # Create a backup directory with backup.json
    let backupSubDir = TestBackupDir / "abc123"
    createDir(backupSubDir)
    let jsonContent = %*{"path": "/home/user/test.txt"}
    writeFile(backupSubDir / "backup.json", $jsonContent)

    let result =
      getBackupDirForSource(TestBackupDir, fullName("/home/user/test.txt").get)
    check result == backupSubDir

  test "Find a backup recorded through a symlinked directory by its full name":
    let real = expandFilename(getTempDir()) / "moe_test_backup_real"
    let link = getTempDir() / "moe_test_backup_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    let backupSubDir = TestBackupDir / "abc123"
    createDir(backupSubDir)
    let old = $(%*{"path": link / "test.txt"})
    writeFile(backupSubDir / "backup.json", old)

    check getBackupDirForSource(TestBackupDir, fullName(real / "test.txt").get) ==
      backupSubDir
    check readFile(backupSubDir / "backup.json") == old

  test "A resolved full name is taken as it is":
    let backupSubDir = TestBackupDir / "abc123"
    createDir(backupSubDir)
    writeFile(
      backupSubDir / "backup.json",
      $(%*{"path": "/link/test.txt", "fullPath": "/real/test.txt"}),
    )

    check getBackupDirForSource(TestBackupDir, fullName("/real/test.txt").get) ==
      backupSubDir

  test "Of directories for one file, the one with the newest backup is taken":
    for (dir, path, newest) in [
      ("a", "/data/./test.txt", "2025-01-15T10:30:45+09:00"),
      ("b", "/data/test.txt", "2025-01-16T10:30:45+09:00"),
      ("c", "/data/sub/../test.txt", "2025-01-14T10:30:45+09:00"),
    ]:
      createDir(TestBackupDir / dir)
      writeFile(TestBackupDir / dir / "backup.json", $(%*{"path": path}))
      writeFile(TestBackupDir / dir / newest, "content")

    check getBackupDirForSource(TestBackupDir, fullName("/data/test.txt").get) ==
      TestBackupDir / "b"

  test "Of directories for one file with no backups, the first by name is taken":
    for dir in ["b", "a"]:
      createDir(TestBackupDir / dir)
      writeFile(TestBackupDir / dir / "backup.json", $(%*{"path": "/data/test.txt"}))

    check getBackupDirForSource(TestBackupDir, fullName("/data/test.txt").get) ==
      TestBackupDir / "a"

  test "Return empty string for different source file":
    let backupSubDir = TestBackupDir / "abc123"
    createDir(backupSubDir)
    let jsonContent = %*{"path": "/home/user/test.txt"}
    writeFile(backupSubDir / "backup.json", $jsonContent)

    let result =
      getBackupDirForSource(TestBackupDir, fullName("/home/user/other.txt").get)
    check result == ""

  test "getBackupFiles returns files for existing source":
    let backupSubDir = TestBackupDir / "def456"
    createDir(backupSubDir)
    let jsonContent = %*{"path": "/home/user/myfile.txt"}
    writeFile(backupSubDir / "backup.json", $jsonContent)
    writeFile(backupSubDir / "2025-01-15T10:30:45+09:00", "backup content")

    let files = getBackupFiles(TestBackupDir, fullName("/home/user/myfile.txt").get)
    check files.len == 1
    check "2025-01-15T10:30:45+09:00" in files

  test "getBackupFiles returns empty seq for non-existent source":
    let files = getBackupFiles(TestBackupDir, fullName("/nonexistent/file.txt").get)
    check files.len == 0

  test "Find existing backup directory when baseBackupDir contains glob metachars":
    # baseBackupDir with `[`, `*`, `?` must be treated as a literal path,
    # not as a glob pattern. Previously walkPattern would fail to match
    # and callers would create a fresh Oid dir on every launch,
    # splitting the backup history.
    let bracketDir = getTempDir() / "moe_test_backup[bracket]*?"
    if dirExists(bracketDir):
      removeDir(bracketDir)
    createDir(bracketDir)
    defer:
      removeDir(bracketDir)

    let backupSubDir = bracketDir / "abc123"
    createDir(backupSubDir)
    let jsonContent = %*{"path": "/home/user/glob.txt"}
    writeFile(backupSubDir / "backup.json", $jsonContent)

    let result = getBackupDirForSource(bracketDir, fullName("/home/user/glob.txt").get)
    check result == backupSubDir

suite "backup - migrateBackupInfo":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "An older backup.json gets the full name of its path":
    let real = expandFilename(getTempDir()) / "moe_test_backup_migrate_real"
    let link = getTempDir() / "moe_test_backup_migrate_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    let backupSubDir = TestBackupDir / "abc123"
    createDir(backupSubDir)
    writeFile(backupSubDir / "backup.json", $(%*{"path": link / "test.txt"}))

    check migrateBackupInfo(TestBackupDir).isOk
    let migrated = json.parseFile(backupSubDir / "backup.json")
    check migrated["path"].getStr == link / "test.txt"
    check migrated["fullPath"].getStr == real / "test.txt"
    check getBackupDirForSource(TestBackupDir, fullName(real / "test.txt").get) ==
      backupSubDir

  test "A backup.json with a full name, or a relative path, is left as it is":
    let known = $(%*{"path": "/link/test.txt", "fullPath": "/real/test.txt"})
    let relative = $(%*{"path": "rel/test.txt"})
    createDir(TestBackupDir / "known")
    createDir(TestBackupDir / "relative")
    writeFile(TestBackupDir / "known" / "backup.json", known)
    writeFile(TestBackupDir / "relative" / "backup.json", relative)

    check migrateBackupInfo(TestBackupDir).isOk
    check readFile(TestBackupDir / "known" / "backup.json") == known
    check readFile(TestBackupDir / "relative" / "backup.json") == relative

  test "Old temporary files a crash left are removed":
    let dir = TestBackupDir / "crashed"
    createDir(dir)
    writeFile(dir / "backup.json", $(%*{"path": "/a.txt", "fullPath": "/a.txt"}))
    for name in [".moe.tmp.state.old", ".moe.tmp.state.new"]:
      writeFile(dir / name, "x")
    setLastModificationTime(
      dir / ".moe.tmp.state.old", getTime() - initDuration(hours = 2)
    )
    check migrateBackupInfo(TestBackupDir).isOk
    check not fileExists(dir / ".moe.tmp.state.old")
    check fileExists(dir / ".moe.tmp.state.new")

  test "No backup directory is not an error":
    cleanupTestDir()
    check migrateBackupInfo(TestBackupDir).isOk

suite "backup - backupBuffer":
  setup:
    cleanupTestDir()

  teardown:
    cleanupTestDir()

  test "Return error when buffer has no file path":
    let
      buf = newTextBuffer()
      config = createTestConfig()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "test content")

    let result = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result.isErr
    check result.error == "No file path"

  test "Successfully backup buffer with file path":
    let testSourceFile = getTempDir() / "moe_test_source.txt"
    writeFile(testSourceFile, "original content")

    let buf = newTextBuffer()
    discard buf.loadFile(testSourceFile)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "new ")

    let config = createTestConfig()
    let result = backupBuffer(buf.fullPath, buf.getTextString(), config)

    check result.isOk
    check result.get().startsWith(TestBackupDir)
    check fileExists(result.get())

    # Verify backup content
    let backupContent = readFile(result.get())
    check "new " in backupContent

    removeFile(testSourceFile)

  when defined(posix):
    proc backupOf(content: string): BackupResult =
      backupBuffer(
        some(storedFullName(getTempDir() / "moe_backup_source.txt")),
        content,
        createTestConfig(),
      )

    test "Backups are for the user alone, whatever the umask":
      let old = umask(0)
      let made = backupOf("secret")
      discard umask(old)
      check made.isOk
      let dir = made.get.parentDir
      check getFilePermissions(made.get) == {fpUserRead, fpUserWrite}
      check getFilePermissions(dir / "backup.json") == {fpUserRead, fpUserWrite}
      for d in [dir, TestBackupDir]:
        check getFilePermissions(d) == {fpUserRead, fpUserWrite, fpUserExec}

    test "A directory for the file that cannot be written is passed over":
      if geteuid() != 0:
        let first = backupOf("x")
        require first.isOk
        let closed = first.get.parentDir
        setFilePermissions(closed, {fpUserRead, fpUserExec})
        let second = backupOf("y")
        setFilePermissions(closed, {fpUserRead, fpUserWrite, fpUserExec})
        check second.isOk
        check second.get.parentDir != closed

    test "A backup directory already there keeps its mode":
      createDir(TestBackupDir)
      let shared = {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpGroupExec}
      setFilePermissions(TestBackupDir, shared)
      check backupOf("x").isOk
      check getFilePermissions(TestBackupDir) == shared

    test "A backup that fails leaves no part of it, and its directory is used again":
      let source = storedFullName(getTempDir() / "moe_backup_source.txt")
      var old: RLimit
      require getrlimit(RLIMIT_FSIZE, old) == 0
      var small = old
      small.rlim_cur = 1000
      let handler = signal(SIGXFSZ, SIG_IGN)
      require setrlimit(RLIMIT_FSIZE, small) == 0
      let failed = backupOf(repeat("x", 5000))
      discard setrlimit(RLIMIT_FSIZE, old)
      discard signal(SIGXFSZ, handler)
      check failed.isErr
      check "File too large" in failed.error
      let dir = getBackupDirForSource(TestBackupDir, source)
      check dir.len > 0
      check getBackupFilesInDir(dir).len == 0
      let made = backupOf(repeat("x", 5000))
      check made.isOk
      check made.get.parentDir == dir

  when defined(posix):
    test "checkCanKeep tells whether a backup could be made, and makes nothing":
      let
        source = some(storedFullName(getTempDir() / "moe_backup_source.txt"))
        config = createTestConfig()
      check checkCanKeep(source, "y", config).isOk
      check not dirExists(TestBackupDir)
      check checkCanKeep(none(FullName), "y", config).isErr

      if geteuid() != 0:
        let made = backupOf("x")
        require made.isOk
        # The base is closed, but the file's own directory takes new backups.
        setFilePermissions(TestBackupDir, {fpUserRead, fpUserExec})
        let own = checkCanKeep(source, "y", config)
        setFilePermissions(made.get.parentDir, {fpUserRead, fpUserExec})
        let
          closed = checkCanKeep(source, "y", config)
          kept = checkCanKeep(source, "x", config)
          again = backupOf("x")
        setFilePermissions(TestBackupDir, {fpUserRead, fpUserWrite, fpUserExec})
        setFilePermissions(made.get.parentDir, {fpUserRead, fpUserWrite, fpUserExec})
        check own.isOk
        check closed.isErr
        # The newest backup holds it already: nothing has to be made.
        check kept.isOk
        check again.isErr and again.error == NoChangesSinceLastBackupError

      removeDir(TestBackupDir)
      createSymlink(getTempDir() / "moe_test_backup_nowhere", TestBackupDir)
      let dangling = checkCanKeep(source, "y", config)
      removeFile(TestBackupDir)
      check dangling.isErr

    test "Only the default directory is closed to other users":
      let
        home = createTempDir("moe_test_backup_home_", "")
        oldHome = getEnv("HOME")
        shared = {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpOthersRead}
        private = {fpUserRead, fpUserWrite, fpUserExec}
      putEnv("HOME", home)
      defer:
        putEnv("HOME", oldHome)
        removeDir(home)
      let
        default = expandBackupDir(DefaultBackupDir)
        chosen = home / "chosen"
      closeDefaultBackupDir()
      check not dirExists(default)
      for dir in [default, chosen]:
        createDir(dir)
        setFilePermissions(dir, shared)
      closeDefaultBackupDir()
      check getFilePermissions(default) == private
      check getFilePermissions(chosen) == shared

      removeDir(default)
      createSymlink(chosen, default)
      closeDefaultBackupDir()
      check getFilePermissions(chosen) == shared

  test "Return error when directory is excluded":
    let root = createTempDir("moe_test_backup_", "")
    defer:
      removeDir(root)
    let testSourceFile = root / "excluded/test.txt"
    createDir(root / "excluded")
    writeFile(testSourceFile, "content")

    let buf = newTextBuffer()
    discard buf.loadFile(testSourceFile)

    let config = createTestConfig(dirToExclude = @[root / "excluded"])
    let result = backupBuffer(buf.fullPath, buf.getTextString(), config)

    check result.isErr
    check result.error == "Directory excluded from backup"

  test "Return error when subdirectory is excluded":
    let root = createTempDir("moe_test_backup_", "")
    defer:
      removeDir(root)
    let testSourceFile = root / "excluded/subdir/test.txt"
    createDir(root / "excluded/subdir")
    writeFile(testSourceFile, "content")

    let buf = newTextBuffer()
    discard buf.loadFile(testSourceFile)

    let config = createTestConfig(dirToExclude = @[root / "excluded"])
    let result = backupBuffer(buf.fullPath, buf.getTextString(), config)

    check result.isErr
    check result.error == "Directory excluded from backup"

  test "A file opened through a symlinked directory is excluded by either name":
    let real = expandFilename(getTempDir()) / "moe_test_backup_real"
    let link = getTempDir() / "moe_test_backup_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    writeFile(real / "test.txt", "content")

    let buf = newTextBuffer()
    discard buf.loadFile(link / "test.txt")
    check buf.fullPathString == real / "test.txt"

    for excluded in [link, real]:
      let result = backupBuffer(
        buf.fullPath, buf.getTextString(), createTestConfig(dirToExclude = @[excluded])
      )
      check result.isErr
      check result.error == "Directory excluded from backup"

  test "A name through a symlink and `..` is excluded where it leads":
    let root = expandFilename(getTempDir()) / "moe_test_backup_dotdot"
    removeDir(root)
    createDir(root / "real" / "sub")
    createDir(root / "real" / "secret")
    createDir(root / "secret")
    createSymlink(root / "real" / "sub", root / "link")
    defer:
      removeDir(root)
    writeFile(root / "real" / "secret" / "x.txt", "content")

    let buf = newTextBuffer()
    discard buf.loadFile(root & "/link/../secret/x.txt")
    check buf.fullPathString == root / "real" / "secret" / "x.txt"

    let config = createTestConfig(dirToExclude = @[root / "secret"])
    check backupBuffer(buf.fullPath, buf.getTextString(), config).isOk

  test "A symlinked excluded directory excludes the file shown by where it leads":
    let real = expandFilename(getTempDir()) / "moe_test_backup_real"
    let link = getTempDir() / "moe_test_backup_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    writeFile(real / "test.txt", "content")

    let buf = newTextBuffer()
    discard buf.loadFile(real / "test.txt")

    let result = backupBuffer(
      buf.fullPath, buf.getTextString(), createTestConfig(dirToExclude = @[link])
    )
    check result.isErr
    check result.error == "Directory excluded from backup"

  test "Do not backup when content unchanged":
    let testSourceFile = getTempDir() / "moe_test_unchanged.txt"
    writeFile(testSourceFile, "same content")

    let buf = newTextBuffer()
    discard buf.loadFile(testSourceFile)

    let config = createTestConfig()

    # First backup should succeed
    let result1 = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result1.isOk

    # Second backup without changes should fail
    let result2 = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result2.isErr
    check result2.error == "No changes since last backup"

    removeFile(testSourceFile)

  test "Create new backup when content changed":
    let testSourceFile = getTempDir() / "moe_test_changed.txt"
    writeFile(testSourceFile, "initial")

    let buf = newTextBuffer()
    discard buf.loadFile(testSourceFile)

    let config = createTestConfig()

    # First backup
    let result1 = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result1.isOk

    # Modify buffer
    discard buf.insertText(BufferPosition(line: 0, column: 0), "modified ")

    # Sleep to ensure different timestamp
    sleep(1100)

    # Second backup should succeed
    let result2 = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result2.isOk
    check result1.get() != result2.get()

    removeFile(testSourceFile)

  test "Reuse existing backup directory for same source file":
    let testSourceFile = getTempDir() / "moe_test_reuse.txt"
    writeFile(testSourceFile, "content v1")

    let buf = newTextBuffer()
    discard buf.loadFile(testSourceFile)

    let config = createTestConfig()

    # First backup
    let result1 = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result1.isOk
    let backupDir1 = result1.get().parentDir

    # Modify and backup again
    discard buf.insertText(BufferPosition(line: 0, column: 0), "v2 ")
    sleep(1100)

    let result2 = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result2.isOk
    let backupDir2 = result2.get().parentDir

    # Should use the same backup directory
    check backupDir1 == backupDir2

    removeFile(testSourceFile)

  test "Exclude pattern should not match partial directory names":
    # Excluding /etc should not exclude /etcfoo
    let root = createTempDir("moe_test_backup_", "")
    defer:
      removeDir(root)
    let testSourceFile = root / "etcfoo/test.txt"
    createDir(root / "etcfoo")
    writeFile(testSourceFile, "content")

    let buf = newTextBuffer()
    discard buf.loadFile(testSourceFile)

    let config = createTestConfig(dirToExclude = @[root / "etc"])
    let result = backupBuffer(buf.fullPath, buf.getTextString(), config)

    # Should succeed because etcfoo is not etc
    check result.isOk

  test "A relative excluded entry excludes nothing, whatever the current directory":
    let dir = expandFilename(getTempDir()) / "moe_test_backup_rel"
    createDir(dir / "build")
    writeFile(dir / "build" / "test.txt", "content")
    let start = getCurrentDir()
    setCurrentDir(dir)
    defer:
      setCurrentDir(start)
      removeDir(dir)

    let buf = newTextBuffer()
    discard buf.loadFile(dir / "build" / "test.txt")

    let config = createTestConfig(dirToExclude = @["build"])
    check backupBuffer(buf.fullPath, buf.getTextString(), config).isOk

  test "A leading ~ in an excluded entry is the home directory":
    let home = expandFilename(getTempDir()) / "moe_test_backup_home"
    createDir(home / "private")
    writeFile(home / "private" / "test.txt", "content")
    let savedHome = getEnv("HOME")
    putEnv("HOME", home)
    defer:
      putEnv("HOME", savedHome)
      removeDir(home)

    let buf = newTextBuffer()
    discard buf.loadFile(home / "private" / "test.txt")

    let config = createTestConfig(dirToExclude = @["~/private"])
    let result = backupBuffer(buf.fullPath, buf.getTextString(), config)
    check result.isErr
    check result.error == DirExcludedFromBackupError
