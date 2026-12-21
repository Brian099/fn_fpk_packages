package trimapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"time"
)

const (
	socketPath = "/var/run/trim_open_gateway_apiscope.socket"
	apiPath    = "http://localhost/api/v1/trimapp"
)

// Client 调用飞牛开放 API（后端仅通过 Unix Socket 访问）
type Client struct {
	appName string
	http    *http.Client
}

// NewClient 创建飞牛 API 客户端。
// appName 通常来自 TRIM_APPNAME；token 每次调用时从 TRIM_API_TOKEN 实时读取，绝不持久化。
func NewClient(appName string) *Client {
	if appName == "" {
		appName = os.Getenv("TRIM_APPNAME")
	}
	if appName == "" {
		appName = "music-toolkit"
	}
	return &Client{
		appName: appName,
		http: &http.Client{
			Transport: &http.Transport{
				DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
					d := net.Dialer{Timeout: 5 * time.Second}
					return d.DialContext(ctx, "unix", socketPath)
				},
			},
			Timeout: 10 * time.Second,
		},
	}
}

type apiRequest struct {
	ReqID   string         `json:"reqId"`
	Req     string         `json:"req"`
	AppName string         `json:"appName"`
	Data    map[string]any `json:"data"`
}

type apiResponse struct {
	ReqID string         `json:"reqId"`
	Code  int            `json:"code"`
	Msg   string         `json:"msg"`
	Data  map[string]any `json:"data"`
}

// call 发起一次开放 API 请求，返回成功时的 data 负载。
func (c *Client) call(req string, data map[string]any) (map[string]any, error) {
	token := os.Getenv("TRIM_API_TOKEN")
	if token == "" {
		return nil, fmt.Errorf("TRIM_API_TOKEN 未注入")
	}

	body, err := json.Marshal(apiRequest{
		ReqID:   fmt.Sprintf("%d", time.Now().UnixNano()),
		Req:     req,
		AppName: c.appName,
		Data:    data,
	})
	if err != nil {
		return nil, err
	}

	httpReq, err := http.NewRequest(http.MethodPost, apiPath, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	httpReq.Header.Set("Content-Type", "application/json")
	httpReq.Header.Set("Authorization", "Bearer "+token)

	resp, err := c.http.Do(httpReq)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, err
	}

	var ar apiResponse
	if err := json.Unmarshal(raw, &ar); err != nil {
		return nil, fmt.Errorf("解析开放 API 响应失败: %v", err)
	}
	if ar.Code != 0 {
		return nil, fmt.Errorf("开放 API %s 失败 (code=%d): %s", req, ar.Code, ar.Msg)
	}
	return ar.Data, nil
}

// GetSharedAccessibleFolders 实时查询管理员为应用共享授权的目录列表。
func (c *Client) GetSharedAccessibleFolders() ([]string, error) {
	data, err := c.call("trim.file.getSharedAccessibleFolders", map[string]any{})
	if err != nil {
		return nil, err
	}
	return parsePaths(data)
}

// GetUserAccessibleFolders 实时查询当前用户（uid 必须来自可信网关 Header）的个人授权目录列表。
// 对应 Scope：trim.file.userAccess。
func (c *Client) GetUserAccessibleFolders(uid int64) ([]string, error) {
	if uid <= 0 {
		return nil, fmt.Errorf("无效的用户 UID")
	}
	data, err := c.call("trim.file.getUserAccessibleFolders", map[string]any{"uid": uid})
	if err != nil {
		return nil, err
	}
	return parsePaths(data)
}

func parsePaths(data map[string]any) ([]string, error) {
	pathsRaw, ok := data["paths"]
	if !ok {
		return nil, fmt.Errorf("开放 API 响应缺少 paths 字段")
	}
	arr, ok := pathsRaw.([]any)
	if !ok {
		return nil, fmt.Errorf("paths 字段类型异常")
	}

	paths := make([]string, 0, len(arr))
	for _, p := range arr {
		if s, ok := p.(string); ok && s != "" {
			paths = append(paths, s)
		}
	}
	return paths, nil
}
