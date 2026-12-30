// demo-api: API mínima para practicar despliegues con Helm.
// Toda la configuración llega por variables de entorno (ConfigMap / Secret).
package main

import (
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

type Item struct {
	ID   int    `json:"id"`
	Name string `json:"name"`
}

var (
	version     = getenv("APP_VERSION", "dev")
	environment = getenv("APP_ENV", "local")
	greeting    = getenv("APP_GREETING", "Hola desde demo-api")
	logLevel    = getenv("LOG_LEVEL", "info")
	apiKey      = os.Getenv("API_KEY") // viene de un Secret
	startDelay  = atoiEnv("STARTUP_DELAY_SECONDS", 0)

	startedAt = time.Now()
	requests  atomic.Int64

	mu     sync.Mutex
	items  = []Item{{1, "helm"}, {2, "kubernetes"}}
	nextID = 3
)

func getenv(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func atoiEnv(k string, def int) int {
	if n, err := strconv.Atoi(os.Getenv(k)); err == nil {
		return n
	}
	return def
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func main() {
	mux := http.NewServeMux()

	// Liveness: el proceso responde.
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"status": "ok"})
	})

	// Readiness: falla durante STARTUP_DELAY_SECONDS para simular un arranque lento.
	mux.HandleFunc("/readyz", func(w http.ResponseWriter, r *http.Request) {
		if time.Since(startedAt) < time.Duration(startDelay)*time.Second {
			writeJSON(w, 503, map[string]string{"status": "starting"})
			return
		}
		writeJSON(w, 200, map[string]string{"status": "ready"})
	})

	mux.HandleFunc("/version", func(w http.ResponseWriter, r *http.Request) {
		host, _ := os.Hostname()
		writeJSON(w, 200, map[string]string{"version": version, "environment": environment, "pod": host})
	})

	// Muestra la configuración efectiva (nunca el valor del secreto).
	mux.HandleFunc("/api/config", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]any{
			"greeting":      greeting,
			"environment":   environment,
			"logLevel":      logLevel,
			"apiKeyPresent": apiKey != "",
		})
	})

	mux.HandleFunc("/api/items", func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		switch r.Method {
		case http.MethodGet:
			writeJSON(w, 200, items)
		case http.MethodPost:
			var it Item
			if err := json.NewDecoder(r.Body).Decode(&it); err != nil || it.Name == "" {
				writeJSON(w, 400, map[string]string{"error": `body esperado: {"name":"..."}`})
				return
			}
			it.ID = nextID
			nextID++
			items = append(items, it)
			writeJSON(w, 201, it)
		default:
			w.WriteHeader(http.StatusMethodNotAllowed)
		}
	})

	// Métricas en formato texto de Prometheus.
	mux.HandleFunc("/metrics", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, "demo_api_requests_total %d\n", requests.Load())
		fmt.Fprintf(w, "demo_api_uptime_seconds %.0f\n", time.Since(startedAt).Seconds())
	})

	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"message": greeting, "version": version})
	})

	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		if logLevel == "debug" {
			log.Printf("%s %s", r.Method, r.URL.Path)
		}
		mux.ServeHTTP(w, r)
	})

	port := getenv("PORT", "8080")
	log.Printf("demo-api %s (env=%s) escuchando en :%s", version, environment, port)
	log.Fatal(http.ListenAndServe(":"+port, handler))
}
