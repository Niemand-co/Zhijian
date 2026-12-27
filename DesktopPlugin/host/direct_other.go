//go:build !windows

package main

import "os/exec"

func startDirectProcess(cmd *exec.Cmd) (func(), error) {
	return func() {}, cmd.Start()
}
