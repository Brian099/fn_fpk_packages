package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"music-toolkit/internal/config"
	"music-toolkit/internal/database"
	"music-toolkit/internal/deduplicator"
	"music-toolkit/internal/detector"
	"music-toolkit/internal/fileop"
	"music-toolkit/internal/server"
)

func TestMagicBytesDetection(t *testing.T) {
	// FLAC
	flacHdr := []byte("fLaC\x00\x00\x00")
	fmtKey, _, ok := detector.DetectByMagicBytes(flacHdr)
	if !ok || fmtKey != "flac" {
		t.Fatalf("expected flac, got %s (ok: %v)", fmtKey, ok)
	}

	// HTML 伪装
	htmlHdr := []byte("<!DOCTYPE html><html><head><title>403 Forbidden</title></head></html>")
	fmtKey, _, ok = detector.DetectByMagicBytes(htmlHdr)
	if !ok || fmtKey != "corrupt_or_text" {
		t.Fatalf("expected corrupt_or_text, got %s (ok: %v)", fmtKey, ok)
	}

	// M4A
	m4aHdr := []byte("\x00\x00\x00\x20ftypM4A \x00\x00\x02\x00isomiso2")
	fmtKey, _, ok = detector.DetectByMagicBytes(m4aHdr)
	if !ok || fmtKey != "m4a" {
		t.Fatalf("expected m4a, got %s (ok: %v)", fmtKey, ok)
	}
}

func TestSongloftDurationClustering(t *testing.T) {
	// 1. 时长相差在 30s 内 -> 聚类为 1 组
	closeSongs := []database.AudioFingerprintRecord{
		{FilePath: "/a.mp3", Duration: 210.0},
		{FilePath: "/b.m4a", Duration: 212.5},
	}
	clusters := deduplicator.ClusterByFingerprintDuration(closeSongs, 30.0)
	if len(clusters) != 1 || len(clusters[0]) != 2 {
		t.Fatalf("expected 1 cluster of 2 songs, got %d", len(clusters))
	}

	// 2. 时长相差大于 30s (片段 vs 全曲) -> 拆分且不足 2 首被丢弃
	farSongs := []database.AudioFingerprintRecord{
		{FilePath: "/short.mp3", Duration: 60.0},
		{FilePath: "/full.flac", Duration: 240.0},
	}
	clustersFar := deduplicator.ClusterByFingerprintDuration(farSongs, 30.0)
	if len(clustersFar) != 0 {
		t.Fatalf("expected 0 clusters, got %d", len(clustersFar))
	}

	// 3. 链式连续相近分布 [200, 215, 230] (相邻 <= 30s) -> 聚合为 1 组
	chainSongs := []database.AudioFingerprintRecord{
		{FilePath: "/1.mp3", Duration: 200.0},
		{FilePath: "/2.mp3", Duration: 215.0},
		{FilePath: "/3.mp3", Duration: 230.0},
	}
	clustersChain := deduplicator.ClusterByFingerprintDuration(chainSongs, 30.0)
	if len(clustersChain) != 1 || len(clustersChain[0]) != 3 {
		t.Fatalf("expected 1 cluster of 3 songs, got %d", len(clustersChain))
	}

	// 4. 未知时长 0 -> 保守不拆分
	unknownSongs := []database.AudioFingerprintRecord{
		{FilePath: "/good.mp3", Duration: 210.0},
		{FilePath: "/unknown.aac", Duration: 0.0},
	}
	clustersUnknown := deduplicator.ClusterByFingerprintDuration(unknownSongs, 30.0)
	if len(clustersUnknown) != 1 || len(clustersUnknown[0]) != 2 {
		t.Fatalf("expected 1 cluster of 2 songs with unknown duration, got %d", len(clustersUnknown))
	}
}

func TestSmartSongScoring(t *testing.T) {
	flacSong := deduplicator.SongItem{
		FilePath:   "/music/song.flac",
		Format:     "flac",
		Bitrate:    900000,
		SampleRate: 44100,
		Title:      "Song",
	}
	mp3Song := deduplicator.SongItem{
		FilePath:   "/music/song.mp3",
		Format:     "mp3",
		Bitrate:    320000,
		SampleRate: 44100,
		Title:      "Song",
	}
	scoreFlac := deduplicator.ScoreSong(flacSong)
	scoreMp3 := deduplicator.ScoreSong(mp3Song)
	if scoreFlac <= scoreMp3 {
		t.Fatalf("lossless flac score (%d) should be greater than mp3 score (%d)", scoreFlac, scoreMp3)
	}
}

func TestDatabaseAndFileOperations(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "music_test_go_*")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	dbPath := filepath.Join(tempDir, "test.db")
	db, err := database.OpenDB(dbPath)
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer db.Close()

	ctx := context.Background()
	rec := &database.AudioFingerprintRecord{
		FilePath:    filepath.Join(tempDir, "song.mp3"),
		FileName:    "song.mp3",
		MTime:       12345.67,
		FileSize:    5000,
		Fingerprint: "AQABc90...",
		Duration:    210.5,
		Format:      "mp3",
		Bitrate:     320000,
	}
	if err := db.UpsertFingerprint(ctx, rec); err != nil {
		t.Fatalf("upsert fingerprint: %v", err)
	}

	cached, err := db.GetFingerprint(ctx, rec.FilePath)
	if err != nil || cached == nil || cached.Fingerprint != "AQABc90..." {
		t.Fatalf("failed to read cached fingerprint: %v", cached)
	}

	// 测试文件操作
	fileOp := fileop.NewFileOperator(tempDir, filepath.Join(tempDir, "output"))
	testFile := filepath.Join(tempDir, "fake.mp3")
	os.WriteFile(testFile, []byte("audio data"), 0644)

	// 原地重命名
	ok, newPath, msg := fileOp.RenameInPlace(testFile, ".m4a")
	if !ok || filepath.Ext(newPath) != ".m4a" {
		t.Fatalf("rename in place failed: %s, msg: %s", newPath, msg)
	}

	// 移入回收站
	ok, recyclePath, msg := fileOp.MoveToRecycleBin(newPath, "", tempDir)
	if !ok || !strings.Contains(recyclePath, "_recycle_bin") {
		t.Fatalf("move to recycle failed: %s, msg: %s", recyclePath, msg)
	}
}

func TestServerRoutingInitialization(t *testing.T) {
	tempDir, _ := os.MkdirTemp("", "server_test_*")
	defer os.RemoveAll(tempDir)
	db, _ := database.OpenDB(filepath.Join(tempDir, "test.db"))
	defer db.Close()

	cfg := &config.Config{
		MusicDir:  tempDir,
		OutputDir: filepath.Join(tempDir, "out"),
		Port:      6826,
	}
	frontendFS := GetFrontendFileSystem()
	srv := server.NewServer(cfg, db, frontendFS)
	handler := srv.Handler()
	if handler == nil {
		t.Fatal("handler should not be nil")
	}

	// 测试无损数据存储与查询
	rec := &database.LosslessRecord{
		FilePath:       filepath.Join(tempDir, "test.flac"),
		FileName:       "test.flac",
		Format:         "flac",
		SampleRate:     44100,
		Bitrate:        900000,
		Duration:       210.5,
		Grade:          "true_lossless",
		GradeText:      "💎 真无损 (CD 音质)",
		CutoffFreqHz:   22050,
		HighFreqEnergy: 28.5,
		Confidence:     92,
		Details:        "测试通过",
		UpdatedAt:      123456,
	}
	if err := db.UpsertLosslessRecord(context.Background(), rec); err != nil {
		t.Fatalf("upsert lossless record failed: %v", err)
	}

	list, err := db.ListLosslessRecords(context.Background())
	if err != nil || len(list) != 1 || list[0].Grade != "true_lossless" {
		t.Fatalf("list lossless records failed: %v, list: %+v", err, list)
	}
}

func TestFormatActionsAPI(t *testing.T) {
	tempDir, _ := os.MkdirTemp("", "format_action_test_*")
	defer os.RemoveAll(tempDir)
	outDir := filepath.Join(tempDir, "output")
	db, _ := database.OpenDB(filepath.Join(tempDir, "test.db"))
	defer db.Close()

	cfg := &config.Config{
		MusicDir:  tempDir,
		OutputDir: outDir,
		Port:      6826,
	}
	frontendFS := GetFrontendFileSystem()
	srv := server.NewServer(cfg, db, frontendFS)
	_ = srv

	// 创建测试 FLAC 文件伪装成 .mp3
	flacHeader := []byte("fLaC\x00\x00\x00\x22\x10\x00\x10\x00")
	fakeFile := filepath.Join(tempDir, "fake_song.mp3")
	os.WriteFile(fakeFile, flacHeader, 0644)

	// 插入一条初始 format_record
	ctx := context.Background()
	db.UpsertFormatRecord(ctx, &database.FormatRecord{
		FilePath:       fakeFile,
		FileName:       "fake_song.mp3",
		CurrentExt:     ".mp3",
		DetectedFormat: "flac",
		SuggestedExt:   ".flac",
		IsMismatch:     1,
		IsAudio:        1,
		Details:        "FLAC 无损音频",
		Status:         "detected",
		UpdatedAt:      123456,
	})

	records, _ := db.ListFormatRecords(ctx)
	if len(records) != 1 || records[0].IsMismatch != 1 {
		t.Fatalf("expected 1 mismatch record, got %d", len(records))
	}

	// 测试数据库 DeleteFormatRecord
	if err := db.DeleteFormatRecord(ctx, fakeFile); err != nil {
		t.Fatalf("DeleteFormatRecord failed: %v", err)
	}
	recordsAfter, _ := db.ListFormatRecords(ctx)
	if len(recordsAfter) != 0 {
		t.Fatalf("expected 0 records after delete, got %d", len(recordsAfter))
	}
}

func TestFeiNiuDatabaseAndServerAPI(t *testing.T) {
	tempDir, _ := os.MkdirTemp("", "feiniu_test_*")
	defer os.RemoveAll(tempDir)
	db, err := database.OpenDB(filepath.Join(tempDir, "test.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer db.Close()

	ctx := context.Background()

	// 1. 初始应无配置
	cfg, err := db.GetFeiNiuConfig(ctx)
	if err != nil || cfg != nil {
		t.Fatalf("expected nil config, got %v", cfg)
	}

	// 2. 保存配置
	now := int64(1700000000)
	err = db.SaveFeiNiuConfig(ctx, &database.FeiNiuConfigRecord{
		ID:           1,
		ServerURL:    "http://172.17.0.1:5666",
		Username:     "admin",
		PasswordHash: "mock-hash",
		DeviceID:     "dev-123",
		AccessCode:   "code-456",
		UserToken:    "token-789",
		UpdatedAt:    now,
	})
	if err != nil {
		t.Fatalf("SaveFeiNiuConfig failed: %v", err)
	}

	// 3. 读取配置
	savedCfg, err := db.GetFeiNiuConfig(ctx)
	if err != nil || savedCfg == nil {
		t.Fatalf("GetFeiNiuConfig failed: %v", err)
	}
	if savedCfg.Username != "admin" || savedCfg.UserToken != "token-789" {
		t.Fatalf("unexpected saved config: %+v", savedCfg)
	}

	// 4. 清除配置
	if err := db.ClearFeiNiuConfig(ctx); err != nil {
		t.Fatalf("ClearFeiNiuConfig failed: %v", err)
	}
	clearedCfg, _ := db.GetFeiNiuConfig(ctx)
	if clearedCfg != nil {
		t.Fatalf("expected nil config after clear, got %+v", clearedCfg)
	}
}

func TestMultiDirectoryConfigAndPathParsing(t *testing.T) {
	// 测试逗号、分号与 Linux 冒号路径切分
	rawPaths := "/vol1/music,/vol2/backup;/vol3/flac"
	parsed := config.ParsePathList(rawPaths)
	if len(parsed) < 3 {
		t.Fatalf("expected at least 3 parsed paths, got %d (%v)", len(parsed), parsed)
	}

	// 测试空路径与空白过滤
	emptyParsed := config.ParsePathList("   ")
	if len(emptyParsed) != 0 {
		t.Fatalf("expected empty result, got %v", emptyParsed)
	}
}

func TestGatewayAdminAuthGate(t *testing.T) {
	tempDir := t.TempDir()
	db, err := database.OpenDB(filepath.Join(tempDir, "auth.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer db.Close()

	cfg := &config.Config{MusicDir: tempDir, OutputDir: filepath.Join(tempDir, "out"), Port: 6828}
	handler := server.NewServer(cfg, db, GetFrontendFileSystem()).Handler()

	admin := func(req *http.Request) {
		req.Header.Set("X-Trim-Userid", "1000")
		req.Header.Set("X-Trim-Username", "admin")
		req.Header.Set("X-Trim-Isadmin", "true")
	}

	// 1) 没有统一网关登录态 Header -> 401
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequest("GET", "/api/format/records", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 without gateway headers, got %d", rec.Code)
	}

	// 2) 非管理员 -> 403
	rec = httptest.NewRecorder()
	req := httptest.NewRequest("GET", "/api/system/status", nil)
	req.Header.Set("X-Trim-Userid", "1001")
	req.Header.Set("X-Trim-Username", "user")
	req.Header.Set("X-Trim-Isadmin", "false")
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for non-admin, got %d", rec.Code)
	}

	// 3) 管理员 -> 200
	rec = httptest.NewRecorder()
	req = httptest.NewRequest("GET", "/api/format/records", nil)
	admin(req)
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 for gateway admin, got %d: %s", rec.Code, rec.Body.String())
	}

	// 4) 本地账号接口已移除，只保留统一网关登录态
	for _, c := range []struct{ method, path string }{
		{"POST", "/api/auth/init"},
		{"POST", "/api/auth/login"},
		{"POST", "/api/auth/logout"},
		{"POST", "/api/feiniu/connect"},
	} {
		rec = httptest.NewRecorder()
		req = httptest.NewRequest(c.method, c.path, strings.NewReader("{}"))
		admin(req)
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusNotFound {
			t.Fatalf("%s %s should be removed (404), got %d", c.method, c.path, rec.Code)
		}
	}

	// 5) auth/status 需要网关登录态，并返回管理员解锁信息
	rec = httptest.NewRecorder()
	req = httptest.NewRequest("GET", "/api/auth/status", nil)
	admin(req)
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 for auth/status, got %d", rec.Code)
	}
	var status struct {
		Unlocked bool `json:"unlocked"`
		Gateway  bool `json:"gateway"`
		IsAdmin  bool `json:"gateway_is_admin"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &status); err != nil || !status.Unlocked || !status.Gateway || !status.IsAdmin {
		t.Fatalf("unexpected auth status: %s", rec.Body.String())
	}
}

func TestGatewayPrefixRoutingAndIndexBase(t *testing.T) {
	t.Setenv("GATEWAY_PREFIX", "/app/music-toolkit")
	tempDir := t.TempDir()
	db, err := database.OpenDB(filepath.Join(tempDir, "prefix.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer db.Close()
	cfg := &config.Config{MusicDir: tempDir, OutputDir: filepath.Join(tempDir, "out"), Port: 6832}
	handler := server.NewServer(cfg, db, GetFrontendFileSystem()).Handler()

	setAdmin := func(req *http.Request) {
		req.Header.Set("X-Trim-Userid", "1000")
		req.Header.Set("X-Trim-Username", "admin")
		req.Header.Set("X-Trim-Isadmin", "true")
	}

	// 网关转发保留前缀，应用需剥离前缀后路由 /api/*
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("GET", "/app/music-toolkit/api/auth/status", nil)
	setAdmin(req)
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("prefixed auth status should be 200, got %d: %s", rec.Code, rec.Body.String())
	}

	// 首页（含无尾斜杠形式）应注入正确的 <base>，供前端相对静态资源与 API 前缀使用
	for _, p := range []string{"/app/music-toolkit", "/app/music-toolkit/"} {
		rec = httptest.NewRecorder()
		req = httptest.NewRequest("GET", p, nil)
		setAdmin(req)
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("%s should be 200, got %d", p, rec.Code)
		}
		if !strings.Contains(rec.Body.String(), `<base href="/app/music-toolkit/">`) {
			t.Fatalf("%s should contain injected base href", p)
		}
		// 只能替换占位符，不能把 JS 中 window.__APP_BASE__ 的属性名也替换掉
		if !strings.Contains(rec.Body.String(), `window.__APP_BASE__ = "/app/music-toolkit"`) {
			t.Fatalf("%s should keep window.__APP_BASE__ identifier and inject its value", p)
		}
		if strings.Contains(rec.Body.String(), "window./app/") {
			t.Fatalf("%s corrupted window.__APP_BASE__ identifier", p)
		}
		if !strings.Contains(rec.Body.String(), "from './static/trimapp.js'") {
			t.Fatalf("%s should use a valid relative module specifier for TrimApp", p)
		}
	}

	// 带前缀的静态资源路由
	rec = httptest.NewRecorder()
	req = httptest.NewRequest("GET", "/app/music-toolkit/static/app.js", nil)
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("prefixed static file should be 200, got %d", rec.Code)
	}
}

func TestFrontendStandaloneAuthorizationFlow(t *testing.T) {
	f, err := GetFrontendFileSystem().Open("app.js")
	if err != nil {
		t.Fatalf("open embedded app.js: %v", err)
	}
	defer f.Close()
	raw, err := io.ReadAll(f)
	if err != nil {
		t.Fatalf("read app.js: %v", err)
	}
	js := string(raw)
	for _, snippet := range []string{
		"sdk.buildAppAuthUrl('pickUserFile'",
		"sdk.parseAppAuthCallback(window.location.href)",
		"waitForAppAuthResult(pop, state)",
		"music-toolkit-app-auth-result",
		"waitForMusicOAuthResult(pop)",
		"music-oauth-result",
		"BroadcastChannel('music-oauth-result-channel')",
	} {
		if !strings.Contains(js, snippet) {
			t.Fatalf("standalone App Auth flow missing %q", snippet)
		}
	}
	// 不能再等待 close 前的 1.5s 宿主探测，否则点击授权按钮后弹窗内容会明显延迟。
	if strings.Contains(js, "await sdk.ready();") {
		t.Fatal("directory authorization should not wait for sdk.ready() host discovery")
	}
}
