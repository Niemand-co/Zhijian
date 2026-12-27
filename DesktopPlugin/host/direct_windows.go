package main

import (
	"os/exec"
	"syscall"
	"unsafe"
)

// JOBOBJECT_EXTENDED_LIMIT_INFORMATION, including the six IO_COUNTERS.
// A dedicated, non-inheritable job closes when this process exits even if
// the desktop app terminates the controller without a normal shutdown.
type directJobLimits struct {
	ProcessTime, JobTime                 int64
	Flags                                uint32
	WorkingSetMinimum, WorkingSetMaximum uintptr
	ActiveProcessLimit                   uint32
	Affinity                             uintptr
	PriorityClass, SchedulingClass       uint32
	IO                                   [6]uint64
	Memory                               [4]uintptr
}

func startDirectProcess(cmd *exec.Cmd) (func(), error) {
	const (
		killOnJobClose  = 0x2000
		extendedLimits  = 9
		createNoWindow  = 0x08000000
		processSetQuota = 0x0100
	)
	kernel := syscall.NewLazyDLL("kernel32.dll")
	job, _, createErr := kernel.NewProc("CreateJobObjectW").Call(0, 0)
	if job == 0 {
		return nil, createErr
	}
	release := func() { syscall.CloseHandle(syscall.Handle(job)) }
	limits := directJobLimits{Flags: killOnJobClose}
	ok, _, setErr := kernel.NewProc("SetInformationJobObject").Call(job,
		extendedLimits, uintptr(unsafe.Pointer(&limits)), unsafe.Sizeof(limits))
	if ok == 0 {
		release()
		return nil, setErr
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
	if err := cmd.Start(); err != nil {
		release()
		return nil, err
	}
	process, err := syscall.OpenProcess(processSetQuota|syscall.PROCESS_TERMINATE, false, uint32(cmd.Process.Pid))
	if err == nil {
		defer syscall.CloseHandle(process)
		ok, _, err = kernel.NewProc("AssignProcessToJobObject").Call(job, uintptr(process))
		if ok != 0 {
			return release, nil
		}
	}
	// Never publish an endpoint whose dedicated child we cannot supervise.
	cmd.Process.Kill()
	cmd.Wait()
	release()
	return nil, err
}
