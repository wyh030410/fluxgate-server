package controller

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/QuantumNous/new-api/common"
	"github.com/gin-gonic/gin"
)

func TestPlaygroundCustomBodyOmitsSamplingParameters(t *testing.T) {
	const body = `{"model":"qa","temperature":0,"top_p":null,"seed":9007199254740993,"metadata":{"temperature":1,"top_p":2}}`
	c, _ := gin.CreateTestContext(httptest.NewRecorder())
	c.Request = httptest.NewRequest(http.MethodPost, "/pg/chat/completions", strings.NewReader(body))
	c.Request.Header.Set("Content-Type", "application/json")
	t.Cleanup(func() { common.CleanupBodyStorage(c) })

	if err := removePlaygroundSamplingParameters(c); err != nil {
		t.Fatal(err)
	}

	// A fresh read on each attempt must use the sanitized body.
	for range 2 {
		var got map[string]json.RawMessage
		if err := common.UnmarshalBodyReusable(c, &got); err != nil {
			t.Fatal(err)
		}
		if len(got) != 3 || string(got["model"]) != `"qa"` ||
			string(got["seed"]) != "9007199254740993" ||
			string(got["metadata"]) != `{"temperature":1,"top_p":2}` {
			t.Fatalf("unexpected playground request: %v", got)
		}
	}
}
