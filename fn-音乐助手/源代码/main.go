package main

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"music-toolkit/internal/config"
	"music-toolkit/internal/database"
	"music-toolkit/internal/server"
)

func main() {
	cfg := config.LoadConfig()

	fmt.Println("==================================================")
	fmt.Println("🎵 Music Toolkit (Go Version: Format Checker & Songloft Dedup)")
	fmt.Printf("📁 音乐库目录: %s\n", cfg.MusicDir)
	fmt.Printf("📂 输出目录: %s\n", cfg.OutputDir)
	fmt.Printf("💾 数据库路径: %s\n", cfg.DBPath)
	fmt.Println("==================================================")

	db, err := database.OpenDB(cfg.DBPath)
	if err != nil {
		slog.Error("打开数据库失败", "err", err)
		os.Exit(1)
	}
	defer db.Close()
	// 旧版本保存的飞牛账号/密码/Token 不再使用，启动时清除，避免遗留密码哈希。
	// 新版本只通过飞牛系统登录态关联，在内存中持有当前 music-token。
	_ = db.ClearFeiNiuConfig(context.Background())

	frontendFS := GetFrontendFileSystem()
	srv := server.NewServer(cfg, db, frontendFS)

	httpServer := &http.Server{
		Handler:      srv.Handler(),
		ReadTimeout:  30 * time.Second,
		WriteTimeout: 60 * time.Second,
		IdleTimeout:  120 * time.Second,
	}

	// 生产环境通过统一网关访问：只监听 Unix Socket，不开放 TCP 端口。
	// 本地开发（未设置 SOCKET_PATH）时才回退 TCP。
	socketPath := strings.TrimSpace(os.Getenv("SOCKET_PATH"))
	var (
		listener  net.Listener
		listenErr error
	)
	if socketPath != "" {
		_ = os.Remove(socketPath)
		listener, listenErr = net.Listen("unix", socketPath)
		if listenErr == nil {
			_ = os.Chmod(socketPath, 0666)
		}
	} else {
		listener, listenErr = net.Listen("tcp", fmt.Sprintf(":%d", cfg.Port))
	}
	if listenErr != nil {
		slog.Error("监听失败", "err", listenErr)
		os.Exit(1)
	}
	if socketPath != "" {
		fmt.Printf("🚀 统一网关 Unix Socket: %s (GATEWAY_PREFIX=%s)\n", socketPath, os.Getenv("GATEWAY_PREFIX"))
	} else {
		fmt.Printf("🚀 开发模式 TCP 地址: http://0.0.0.0:%d\n", cfg.Port)
	}

	go func() {
		if err := httpServer.Serve(listener); err != nil && err != http.ErrServerClosed {
			slog.Error("HTTP 服务异常退出", "err", err)
			os.Exit(1)
		}
	}()

	// 捕获系统退出信号实现平滑退出
	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	<-quit

	slog.Info("正在关闭服务...")
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	if err := httpServer.Shutdown(ctx); err != nil {
		slog.Error("服务关闭出错", "err", err)
	}
	if socketPath != "" {
		_ = os.Remove(socketPath)
	}
	slog.Info("服务已安全退出")
}
