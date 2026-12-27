//go:build !windows

package main

import (
	"context"
	"errors"
	"os"
)

func quickExecutable(context.Context, func(string)) (*os.File, error) {
	return nil, errors.New("Cloudflare 临时隧道仅在 Windows 桌面插件中可用。")
}
