package main

import (
	"tunhub.local/mihomo/runtime"
	"tunhub.local/mihomo/validator"
	"encoding/json"
	"io"
	"os"
	"time"
)

func main() {
	// No inherited hooks, user config or secrets in arguments. One request only.
	if len(os.Args) != 2 {
		os.Exit(2)
	}
	// After the longest request (probe.Budget) has answered.
	time.AfterFunc(23*time.Second, func() { os.Exit(3) })
	input, err := io.ReadAll(io.LimitReader(os.Stdin, validator.MaxInput*4+1))
	if err != nil {
		os.Exit(2)
	}
	result := runtime.Execute(input, os.Args[1])
	_ = json.NewEncoder(os.Stdout).Encode(result)
}
