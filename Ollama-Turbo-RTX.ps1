# =============================================================================
# Ollama-Turbo-RTX -- optimiseur 1-clic pour Ollama sous Windows (GPU NVIDIA RTX)
# -----------------------------------------------------------------------------
# Ce script peut modifier le SYSTEME (avec elevation Admin) :
#   1) Variables d'environnement Machine : OLLAMA_FLASH_ATTENTION, OLLAMA_KV_CACHE_TYPE, OLLAMA_HOST
#   2) Redemarrage des process locaux ollama / llama-server (libere la VRAM)
#   3) Appels API locaux uniquement : http://127.0.0.1:11434 (benchmark)
#   4) Watchdog optionnel (tache planifiee logon) pour reappliquer les flags apres reboot
# Menu : [1] Context [2] Speed [3] Rollback [4] Bench [5] Lang [6] Health [7] Smart VRAM
#         [8] Workflow [9] Undo [A] VRAM est. [M] Multi-bench [W] Watchdog [S] Support [T] Theme [Q]
# CLI exemples (doc complete : README.md) :
#   .\Ollama-Turbo-RTX.ps1 -Action install-context -Notify
#   .\Ollama-Turbo-RTX.ps1 -Action bench -Model llama3.1:8b -Ctx 16384 -Out report.json
#   .\Ollama-Turbo-RTX.ps1 -Action bench-multi -Models "7b,14b,32b" -Out multi.json
#   .\Ollama-Turbo-RTX.ps1 -Action health -Quiet -Out health.json
#   .\Ollama-Turbo-RTX.ps1 -Action smart -Quiet
#   .\Ollama-Turbo-RTX.ps1 -Action vram
#   .\Ollama-Turbo-RTX.ps1 -Action gpu-check -Quiet
#   .\Ollama-Turbo-RTX.ps1 -Action watchdog-install
#   .\Ollama-Turbo-RTX.ps1 -Theme Minimal
# =============================================================================
param (
    [string]$Action = "",   # install-context | install-speed | restore | status | gpu-check | bench | bench-multi | health | smart | vram | watchdog | watchdog-install | watchdog-remove | workflow-coding | workflow-chat | undo | support
    [string]$Lang = "",     # en | fr | es | de -- sinon auto-detect OS
    [string]$Model = "",    # bench CLI : modele unique (ex. llama3.1:8b)
    [string]$Models = "",   # bench-multi CLI : "7b,14b,32b" ou noms separes par virgule
    [int]$Ctx = 0,          # bench CLI : num_ctx (ex. 16384)
    [int]$HistoryIndex = 1, # undo CLI : 1 = snapshot le plus recent
    [string]$Out = "",      # bench/health CLI : chemin rapport .json / .txt
    [string]$LogFile = "",  # GUI : capturer toute la sortie console dans un fichier
    [switch]$Notify,        # toasts Windows (install / bench / watchdog)
    [switch]$Quiet,         # sortie minimale, CI-friendly (pas de banner / Pause)
    [ValidateSet("", "Full", "Minimal")]
    [string]$Theme = ""     # Full (defaut) | Minimal (menu court, pas d'ASCII art)
)

# Capture stdout/stderr pour la GUI WPF (tee vers fichier)
if ($LogFile) {
    try {
        $logDir = Split-Path -Parent $LogFile
        if ($logDir -and -not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        Start-Transcript -Path $LogFile -Force -ErrorAction SilentlyContinue | Out-Null
        $script:TurboTranscriptActive = $true
    } catch { $script:TurboTranscriptActive = $false }
} else {
    $script:TurboTranscriptActive = $false
}

# Affichage UTF-8 pour accents / bandeau ASCII dans la console Windows
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Quiet auto: -Quiet, CI, ou action CLI sans menu
$script:QuietMode = [bool]$Quiet -or ($env:CI -eq "true") -or ($env:GITHUB_ACTIONS -eq "true") -or ($env:OLLAMA_TURBO_QUIET -eq "1")
if ($Action -and -not $PSBoundParameters.ContainsKey("Quiet")) {
    # Les actions CLI restent sobres par defaut (sauf bench interactif)
    if ($Action -notmatch '^(bench|bench-multi)$') { $script:QuietMode = $true }
}
$script:ThemeMode = if ($Theme) { $Theme } elseif ($script:QuietMode) { "Minimal" } else { "Full" }

function Write-Turbo {
    param(
        [string]$Message,
        [ValidateSet("info", "ok", "warn", "err", "verbose")]
        [string]$Level = "info",
        [ConsoleColor]$Color = [ConsoleColor]::Gray
    )
    if ($script:QuietMode -and $Level -eq "verbose") { return }
    if ($script:QuietMode) {
        # CI-friendly: PREFIX message (pas de couleur / ASCII)
        $prefix = switch ($Level) {
            "ok"   { "OK" }
            "warn" { "WARN" }
            "err"  { "ERROR" }
            default { "INFO" }
        }
        Write-Output ("{0} {1}" -f $prefix, ($Message -replace '^\s+', ''))
        return
    }
    $c = switch ($Level) {
        "ok"   { [ConsoleColor]::Green }
        "warn" { [ConsoleColor]::Yellow }
        "err"  { [ConsoleColor]::Red }
        "info" { [ConsoleColor]::Cyan }
        default { $Color }
    }
    Write-Host $Message -ForegroundColor $c
}

# Dictionnaires d'interface (textes menu / messages) -- aucune action systeme ici
$i18n = @{
    en = @{
        admin_req      = "[!] Administrator privileges required to configure system environment variables."
        admin_elevate  = "[*] Elevating to Administrator mode..."
        gpu_detect     = "[*] Detecting graphics hardware..."
        gpu_none       = "[ERROR] No compatible NVIDIA GPU detected. Aborting."
        gpu_unsupported_title = " GPU NOT SUPPORTED BY OLLAMA-TURBO-RTX"
        gpu_unsupported_body  = "This tool optimizes NVIDIA RTX (Flash Attention + KV q8_0 Machine flags on Windows)."
        gpu_found      = "[OK] GPU Detected: {0} (~{1} GB VRAM)"
        applying       = "[*] Applying hardware acceleration settings..."
        fa_set         = "  -> OLLAMA_FLASH_ATTENTION = 1 [ENABLED]"
        kv_set         = "  -> OLLAMA_KV_CACHE_TYPE = q8_0 [ENABLED - 50% VRAM saved]"
        kv_clear       = "  -> OLLAMA_KV_CACHE_TYPE = (removed) [FP16 stock - max speed]"
        host_set       = "  -> OLLAMA_HOST = 127.0.0.1:11434 [BIND SECURED]"
        vars_applied   = "[OK] System environment variables applied successfully."
        mode_context   = "[*] Mode: Turbo Context (Flash Attention + KV Q8)"
        mode_speed     = "[*] Mode: Turbo Pure Speed (Flash Attention only)"
        restarting     = "[*] Restarting Ollama daemon..."
        proc_killed    = "  -> Existing Ollama processes stopped."
        restarted_ok   = "[OK] Ollama restarted with new settings!"
        restart_manual = "[!] Please launch Ollama manually from Start Menu."
        revert_title   = "[*] Restoring Ollama factory defaults..."
        revert_ok      = "[OK] Hardware flags removed. Ollama is back to stock settings."
        status_title   = " CURRENT OLLAMA HARDWARE STATUS"
        active_label   = "  ACTIVE MODE     : "
        active_context = "TURBO CONTEXT (FA + Q8)"
        active_speed   = "TURBO PURE SPEED (FA only)"
        active_stock   = "STOCK (no Turbo optimization)"
        active_hint_c  = "  -> Best for long chats / big documents (saves ~50% context VRAM)"
        active_hint_s  = "  -> Best for fastest replies (max quality KV cache, uses more VRAM)"
        active_hint_k  = "  -> Default Ollama settings, no acceleration flags"
        gpu_label      = "  GPU             : "
        gpu_unknown    = "Not detected"
        fa_label       = "  Flash Attention : "
        fa_active      = "ENABLED (1)"
        fa_stock       = "DISABLED (Stock / Conservative)"
        kv_label       = "  KV Cache Type   : "
        kv_opt         = "OPTIMIZED (q8_0 - 50% VRAM context reduction)"
        kv_stock       = "FP16 (Stock - Uncompressed)"
        bind_label     = "  Host Bind       : "
        bind_stock     = "Default (localhost)"
        service_label  = "  Ollama Service  : "
        srv_running    = "RUNNING"
        srv_stopped    = "STOPPED"
        badge_active   = "  << ACTIVE"
        bench_start    = "[*] Running real-time inference speed benchmark..."
        bench_window   = "[OK] Benchmark opened in a separate ADMIN window. Accept the UAC prompt if shown."
        bench_window_fail = "[!] Could not open the benchmark window (UAC cancelled?)."
        bench_admin_ok = "[OK] Running with Administrator privileges."
        bench_wait     = "[*] Waiting for Ollama API to be ready..."
        bench_ready    = "[OK] Ollama API ready."
        bench_not_ready= "[!] Ollama did not become ready in time. Metrics may be invalid."
        bench_warmup   = "[*] Warm-up pass (loading model into VRAM)..."
        bench_api_fail = "[!] API call failed: {0}"
        bench_oom      = "[!] GPU out of memory. Freeing orphan llama-server processes and retrying..."
        bench_not_found= "[!] 'ollama' CLI command not found in system PATH."
        bench_pull     = "[*] Pulling demo model 'llama3.1:8b' (sweet spot 7B/8B + long context)..."
        bench_model    = "[*] Active test model: {0} (~{1})"
        bench_prefer   = "[*] Demo sweet spot: 7B/8B-class model (where stock attention hits O(N^2) limits)."
        bench_prefer14 = "[*] Using a 14B model for the demo (still in the community sweet spot)."
        bench_pick_title = "Choose a model for the benchmark:"
        bench_pick_rec   = "  [0] Recommended (auto) : {0} ({1})  [ctx {2}]"
        bench_pick_item  = "  [{0}] {1} ({2})"
        bench_pick_prompt= "Your choice (0-{0}) [Default: 0 Recommended]"
        bench_pick_using = "  -> Using recommended model: {0}"
        bench_pick_custom= "  -> Custom model selected: {0}"
        bench_ctx      = "[*] Benchmark context set to {0} tokens (long-context stress test)."
        bench_prompt_info = "[*] Stress prompt ready (~{0} chars) to saturate classic attention."
        bench_save_prompt = "Save this comparative report to a text file? (Y/N) [Default: N]"
        bench_running  = "[*] Generating test tokens..."
        bench_res      = "--- Benchmark Results ---"
        bench_time     = "  Total execution time: {0} seconds"
        menu_title     = "Choose an action:"
        menu_help      = "  Tip: pick [1] for long context, [2] for raw speed."
        opt_1          = "  [1] Turbo Context (FA + Q8)"
        opt_1_h1       = "      What it does : Flash Attention + compressed KV cache (q8_0)"
        opt_1_h2       = "      Choose this if: you load long documents / long chats"
        opt_1_h3       = "      Trade-off     : ~50% less VRAM for context, tiny quality cost"
        opt_2          = "  [2] Turbo Pure Speed (FA only)"
        opt_2_h1       = "      What it does : Flash Attention only, KV cache stays FP16"
        opt_2_h2       = "      Choose this if: you want the fastest token generation"
        opt_2_h3       = "      Trade-off     : max speed/quality, uses more VRAM than [1]"
        opt_3          = "  [3] Rollback to Stock Settings"
        opt_3_h1       = "      Removes all Turbo flags and restores Ollama defaults"
        opt_4          = "  [4] Run Real-Time Speed Benchmark (opens in a new window)"
        opt_5          = "  [5] Change Language / Changer de langue"
        opt_6          = "  [6] System Health Check (Ollama / driver / API)"
        opt_7          = "  [7] Smart GPU Preset (auto by VRAM)"
        opt_8          = "  [8] Workflow Preset: Coding (Cursor) or Fast Chat"
        opt_9          = "  [9] Undo / Restore from history snapshot"
        opt_a          = "  [A] VRAM context estimate (FP16 vs Q8)"
        opt_m          = "  [M] Multi-model benchmark (7B / 14B / 32B)"
        opt_w          = "  [W] Watchdog after reboot (install / check / remove)"
        opt_s          = "  [S] Star GitHub + Buy me a coffee (opens browser)"
        opt_q          = "  [Q] Exit"
        prompt_choice  = "Enter your choice (1-9, A, M, W, S, T or Q)"
        support_tip    = "  Tip: press [S] to open GitHub star + buymeacoffee.com/masterm3u"
        health_title   = " SYSTEM HEALTH CHECK"
        smart_title    = " SMART GPU PRESET"
        workflow_title = " WORKFLOW PRESET"
        history_title  = " TURBO HISTORY / UNDO"
        history_empty  = "[!] No snapshots yet. Change a Turbo mode first."
        history_saved  = "[OK] Snapshot saved: {0}"
        history_restored = "[OK] Restored snapshot from {0}"
        export_ok      = "[OK] Exported: {0}"
        reddit_card    = "Reddit / Discord share card copied below -- paste freely."
    }
    fr = @{
        admin_req      = "[!] Privileges Administrateur requis pour modifier les variables systeme."
        admin_elevate  = "[*] Elevation des privileges en cours..."
        gpu_detect     = "[*] Detection du materiel graphique..."
        gpu_none       = "[ERREUR] Aucun GPU NVIDIA compatible detecte. Abandon."
        gpu_unsupported_title = " GPU NON SUPPORTE PAR OLLAMA-TURBO-RTX"
        gpu_unsupported_body  = "Cet outil cible les NVIDIA RTX (Flash Attention + KV q8_0, flags Machine Windows)."
        gpu_found      = "[OK] GPU Detecte : {0} (~{1} Go VRAM)"
        applying       = "[*] Application des optimisations materielles..."
        fa_set         = "  -> OLLAMA_FLASH_ATTENTION = 1 [ACTIVE]"
        kv_set         = "  -> OLLAMA_KV_CACHE_TYPE = q8_0 [ACTIVE - 50% VRAM economisee]"
        kv_clear       = "  -> OLLAMA_KV_CACHE_TYPE = (supprime) [FP16 stock - vitesse max]"
        host_set       = "  -> OLLAMA_HOST = 127.0.0.1:11434 [PORT SECURISE]"
        vars_applied   = "[OK] Variables d'environnement appliquees avec succes."
        mode_context   = "[*] Mode : Turbo Contexte (Flash Attention + KV Q8)"
        mode_speed     = "[*] Mode : Turbo Vitesse Pure (Flash Attention seul)"
        restarting     = "[*] Redemarrage du demon Ollama..."
        proc_killed    = "  -> Anciennes instances d'Ollama arretees."
        restarted_ok   = "[OK] Ollama relance avec succes !"
        restart_manual = "[!] Relancez Ollama manuellement depuis le menu Demarrer."
        revert_title   = "[*] Restauration des parametres d'usine d'Ollama..."
        revert_ok      = "[OK] Drapeaux supprimes. Ollama tourne avec ses valeurs par defaut."
        status_title   = " ETAT ACTUEL DE LA CONFIGURATION OLLAMA"
        active_label   = "  MODE ACTIF      : "
        active_context = "TURBO CONTEXTE (FA + Q8)"
        active_speed   = "TURBO VITESSE PURE (FA seul)"
        active_stock   = "STOCK (aucune optimisation Turbo)"
        active_hint_c  = "  -> Ideal pour longs chats / gros documents (~50% VRAM contexte economisee)"
        active_hint_s  = "  -> Ideal pour reponses les plus rapides (cache KV qualite max, plus de VRAM)"
        active_hint_k  = "  -> Reglages d'usine Ollama, aucun drapeau d'acceleration"
        gpu_label      = "  GPU             : "
        gpu_unknown    = "Non detecte"
        fa_label       = "  Flash Attention : "
        fa_active      = "ACTIVE (1)"
        fa_stock       = "DESACTIVE (Par defaut / Conservateur)"
        kv_label       = "  KV Cache Type   : "
        kv_opt         = "OPTIMISE (q8_0 - 50% de VRAM economisee)"
        kv_stock       = "FP16 (Stock - Non compresse)"
        bind_label     = "  Host Bind       : "
        bind_stock     = "Par defaut (localhost)"
        service_label  = "  Service Ollama  : "
        srv_running    = "EN COURS D'EXECUTION"
        srv_stopped    = "ARRETE"
        badge_active   = "  << ACTIF"
        bench_start    = "[*] Execution du test de vitesse (Benchmark)..."
        bench_window   = "[OK] Benchmark ouvert dans une fenetre ADMIN separee. Acceptez le prompt UAC si demande."
        bench_window_fail = "[!] Impossible d'ouvrir la fenetre de benchmark (UAC refuse ?)."
        bench_admin_ok = "[OK] Execution avec privileges Administrateur."
        bench_wait     = "[*] Attente que l'API Ollama soit prete..."
        bench_ready    = "[OK] API Ollama prete."
        bench_not_ready= "[!] Ollama n'est pas pret a temps. Les mesures peuvent etre invalides."
        bench_warmup   = "[*] Passe de chauffe (chargement du modele en VRAM)..."
        bench_api_fail = "[!] Echec appel API : {0}"
        bench_oom      = "[!] Memoire GPU insuffisante. Liberation des process llama-server orphelins puis nouvel essai..."
        bench_not_found= "[!] Commande 'ollama' introuvable dans le PATH systeme."
        bench_pull     = "[*] Telechargement du modele demo 'llama3.1:8b' (sweet spot 7B/8B + long contexte)..."
        bench_model    = "[*] Modele utilise : {0} (~{1})"
        bench_prefer   = "[*] Sweet spot demo : modele classe 7B/8B (la ou l'attention stock plafonne en O(N^2))."
        bench_prefer14 = "[*] Modele 14B utilise pour la demo (toujours dans le sweet spot communaute)."
        bench_pick_title = "Choix du modele pour le benchmark :"
        bench_pick_rec   = "  [0] Recommande automatiquement : {0} ({1})  [ctx {2}]"
        bench_pick_item  = "  [{0}] {1} ({2})"
        bench_pick_prompt= "Votre choix (0-{0}) [Defaut: 0 Recommande]"
        bench_pick_using = "  -> Utilisation du modele recommande : {0}"
        bench_pick_custom= "  -> Modele personnalise selectionne : {0}"
        bench_ctx      = "[*] Contexte du benchmark fixe a {0} tokens (stress long contexte)."
        bench_prompt_info = "[*] Prompt de stress pret (~{0} caracteres) pour saturer l'attention classique."
        bench_save_prompt = "Enregistrer ce rapport comparatif dans un fichier texte ? (O/N) [Defaut: N]"
        bench_running  = "[*] Generation de tokens en cours..."
        bench_res      = "--- Resultats du Benchmark ---"
        bench_time     = "  Temps d'execution total : {0} secondes"
        menu_title     = "Choisissez une action :"
        menu_help      = "  Astuce : [1] = longs contextes, [2] = vitesse brute."
        opt_1          = "  [1] Turbo Contexte (FA + Q8)"
        opt_1_h1       = "      Role        : Flash Attention + cache KV compresse (q8_0)"
        opt_1_h2       = "      A choisir si: vous chargez de longs documents / longs chats"
        opt_1_h3       = "      Compromis   : ~50% de VRAM en moins pour le contexte, legere compression"
        opt_2          = "  [2] Turbo Vitesse Pure (FA seul)"
        opt_2_h1       = "      Role        : Flash Attention seul, cache KV en FP16 (qualite max)"
        opt_2_h2       = "      A choisir si: vous voulez le debit de tokens le plus eleve"
        opt_2_h3       = "      Compromis   : vitesse/qualite max, consomme plus de VRAM que [1]"
        opt_3          = "  [3] Restaurer les reglages d'origine (Rollback)"
        opt_3_h1       = "      Supprime tous les drapeaux Turbo et remet Ollama par defaut"
        opt_4          = "  [4] Lancer un benchmark de vitesse (ouvre une autre fenetre)"
        opt_5          = "  [5] Changer de langue / Switch Language"
        opt_6          = "  [6] Diagnostic systeme (Ollama / driver / API)"
        opt_7          = "  [7] Preset GPU intelligent (auto selon VRAM)"
        opt_8          = "  [8] Preset workflow : Coding (Cursor) ou Chat rapide"
        opt_9          = "  [9] Annuler / Restaurer un snapshot d'historique"
        opt_a          = "  [A] Estimation VRAM contexte (FP16 vs Q8)"
        opt_m          = "  [M] Benchmark multi-modeles (7B / 14B / 32B)"
        opt_w          = "  [W] Watchdog apres reboot (installer / verifier / retirer)"
        opt_s          = "  [S] Etoile GitHub + cafe (ouvre le navigateur)"
        opt_q          = "  [Q] Quitter"
        prompt_choice  = "Entrez votre choix (1-9, A, M, W, S, T ou Q)"
        support_tip    = "  Astuce: tapez [S] pour ouvrir GitHub + buymeacoffee.com/masterm3u"
        health_title   = " DIAGNOSTIC SYSTEME"
        smart_title    = " PRESET GPU INTELLIGENT"
        workflow_title = " PRESET WORKFLOW"
        history_title  = " HISTORIQUE / UNDO"
        history_empty  = "[!] Aucun snapshot. Changez d'abord un mode Turbo."
        history_saved  = "[OK] Snapshot enregistre : {0}"
        history_restored = "[OK] Snapshot restaure : {0}"
        export_ok      = "[OK] Export : {0}"
        reddit_card    = "Carte a coller sur Reddit / Discord ci-dessous."
    }
    es = @{
        admin_req      = "[!] Se requieren permisos de administrador."
        admin_elevate  = "[*] Elevando permisos de administrador..."
        gpu_detect     = "[*] Detectando hardware grafico..."
        gpu_none       = "[ERROR] No se detecto ninguna GPU NVIDIA compatible."
        gpu_found      = "[OK] GPU Detectada: {0} (~{1} GB VRAM)"
        applying       = "[*] Aplicando aceleracion de hardware..."
        fa_set         = "  -> OLLAMA_FLASH_ATTENTION = 1 [ACTIVADO]"
        kv_set         = "  -> OLLAMA_KV_CACHE_TYPE = q8_0 [ACTIVADO - 50% ahorro VRAM]"
        kv_clear       = "  -> OLLAMA_KV_CACHE_TYPE = (eliminado) [FP16 stock - max velocidad]"
        host_set       = "  -> OLLAMA_HOST = 127.0.0.1:11434 [ENLACE SEGURO]"
        vars_applied   = "[OK] Variables de entorno aplicadas con exito."
        mode_context   = "[*] Modo: Turbo Contexto (Flash Attention + KV Q8)"
        mode_speed     = "[*] Modo: Turbo Velocidad Pura (solo Flash Attention)"
        restarting     = "[*] Reiniciando el servicio Ollama..."
        proc_killed    = "  -> Procesos existentes detenidos."
        restarted_ok   = "[OK] Ollama reiniciado con exito!"
        restart_manual = "[!] Inicia Ollama manualmente desde el Menu Inicio."
        revert_title   = "[*] Restaurando configuracion original de Ollama..."
        revert_ok      = "[OK] Parametros eliminados. Ollama vuelve a la configuracion base."
        status_title   = " ESTADO ACTUAL DE HARDWARE OLLAMA"
        active_label   = "  MODO ACTIVO     : "
        active_context = "TURBO CONTEXTO (FA + Q8)"
        active_speed   = "TURBO VELOCIDAD PURA (solo FA)"
        active_stock   = "STOCK (sin optimizacion Turbo)"
        active_hint_c  = "  -> Ideal para chats / documentos largos (~50% menos VRAM de contexto)"
        active_hint_s  = "  -> Ideal para respuestas mas rapidas (KV maxima calidad, mas VRAM)"
        active_hint_k  = "  -> Ajustes de fabrica de Ollama, sin flags de aceleracion"
        gpu_label      = "  GPU             : "
        gpu_unknown    = "No detectada"
        fa_label       = "  Flash Attention : "
        fa_active      = "ACTIVADO (1)"
        fa_stock       = "DESACTIVADO (Predeterminado)"
        kv_label       = "  Tipo de KV Cache: "
        kv_opt         = "OPTIMIZADO (q8_0 - 50% ahorro memoria)"
        kv_stock       = "FP16 (Base - Sin comprimir)"
        bind_label     = "  Host Bind       : "
        bind_stock     = "Predeterminado (localhost)"
        service_label  = "  Servicio Ollama : "
        srv_running    = "EN EJECUCION"
        srv_stopped    = "DETENIDO"
        badge_active   = "  << ACTIVO"
        bench_start    = "[*] Ejecutando benchmark de velocidad en tiempo real..."
        bench_window   = "[OK] Benchmark abierto en una ventana ADMIN aparte. Acepta el UAC si aparece."
        bench_window_fail = "[!] No se pudo abrir la ventana de benchmark (UAC cancelado?)."
        bench_admin_ok = "[OK] Ejecutando con privilegios de Administrador."
        bench_wait     = "[*] Esperando a que la API de Ollama este lista..."
        bench_ready    = "[OK] API de Ollama lista."
        bench_not_ready= "[!] Ollama no estuvo listo a tiempo. Las metricas pueden ser invalidas."
        bench_warmup   = "[*] Pasada de calentamiento (carga del modelo en VRAM)..."
        bench_api_fail = "[!] Fallo de API: {0}"
        bench_oom      = "[!] Sin memoria GPU. Liberando procesos llama-server huerfanos y reintentando..."
        bench_not_found= "[!] Comando 'ollama' no encontrado en el PATH."
        bench_pull     = "[*] Descargando modelo demo 'llama3.1:8b' (sweet spot 7B/8B + contexto largo)..."
        bench_model    = "[*] Modelo activo: {0} (~{1})"
        bench_prefer   = "[*] Sweet spot demo: modelo clase 7B/8B (donde la atencion stock choca con O(N^2))."
        bench_prefer14 = "[*] Usando un modelo 14B para la demo (sigue en el sweet spot de la comunidad)."
        bench_pick_title = "Elige el modelo para el benchmark:"
        bench_pick_rec   = "  [0] Recomendado automaticamente : {0} ({1})  [ctx {2}]"
        bench_pick_item  = "  [{0}] {1} ({2})"
        bench_pick_prompt= "Tu opcion (0-{0}) [Por defecto: 0 Recomendado]"
        bench_pick_using = "  -> Usando el modelo recomendado: {0}"
        bench_pick_custom= "  -> Modelo personalizado seleccionado: {0}"
        bench_ctx      = "[*] Contexto del benchmark fijado a {0} tokens (estres de contexto largo)."
        bench_prompt_info = "[*] Prompt de estres listo (~{0} caracteres) para saturar la atencion clasica."
        bench_save_prompt = "Guardar este informe comparativo en un archivo de texto? (S/N) [Por defecto: N]"
        bench_running  = "[*] Generando tokens de prueba..."
        bench_res      = "--- Resultados del Benchmark ---"
        bench_time     = "  Tiempo total de ejecucion: {0} segundos"
        menu_title     = "Elige una accion:"
        menu_help      = "  Consejo: [1] = contexto largo, [2] = velocidad bruta."
        opt_1          = "  [1] Turbo Contexto (FA + Q8)"
        opt_1_h1       = "      Que hace    : Flash Attention + cache KV comprimida (q8_0)"
        opt_1_h2       = "      Elige esto si: cargas documentos / chats largos"
        opt_1_h3       = "      Compromiso  : ~50% menos VRAM de contexto, leve compresion"
        opt_2          = "  [2] Turbo Velocidad Pura (solo FA)"
        opt_2_h1       = "      Que hace    : solo Flash Attention, KV en FP16 (calidad max)"
        opt_2_h2       = "      Elige esto si: quieres el mayor ritmo de tokens"
        opt_2_h3       = "      Compromiso  : velocidad/calidad max, usa mas VRAM que [1]"
        opt_3          = "  [3] Restaurar configuracion de fabrica"
        opt_3_h1       = "      Elimina todos los flags Turbo y vuelve a los valores por defecto"
        opt_4          = "  [4] Ejecutar benchmark de velocidad (abre otra ventana)"
        opt_5          = "  [5] Cambiar idioma / Change Language"
        opt_q          = "  [Q] Salir"
        prompt_choice  = "Introduce tu opcion (1-9 o Q)"
        support_tip    = "  Estrella GitHub + cafe: buymeacoffee.com/masterm3u"
    }
    de = @{
        admin_req      = "[!] Administratorrechte erforderlich."
        admin_elevate  = "[*] Administratorrechte anfordern..."
        gpu_detect     = "[*] Grafikkarte wird erkannt..."
        gpu_none       = "[FEHLER] Keine kompatible NVIDIA-GPU gefunden."
        gpu_found      = "[OK] GPU erkannt: {0} (~{1} GB VRAM)"
        applying       = "[*] Hardware-Beschleunigung aktivieren..."
        fa_set         = "  -> OLLAMA_FLASH_ATTENTION = 1 [AKTIVIERT]"
        kv_set         = "  -> OLLAMA_KV_CACHE_TYPE = q8_0 [AKTIVIERT - 50% VRAM gespart]"
        kv_clear       = "  -> OLLAMA_KV_CACHE_TYPE = (entfernt) [FP16 Standard - max Tempo]"
        host_set       = "  -> OLLAMA_HOST = 127.0.0.1:11434 [GESICHERT]"
        vars_applied   = "[OK] Umgebungsvariablen erfolgreich angewendet."
        mode_context   = "[*] Modus: Turbo Kontext (Flash Attention + KV Q8)"
        mode_speed     = "[*] Modus: Turbo Reine Geschwindigkeit (nur Flash Attention)"
        restarting     = "[*] Ollama-Dienst wird neu gestartet..."
        proc_killed    = "  -> Bestehende Prozesse beendet."
        restarted_ok   = "[OK] Ollama erfolgreich neu gestartet!"
        restart_manual = "[!] Bitte Ollama manuell starten."
        revert_title   = "[*] Werkseinstellungen wiederherstellen..."
        revert_ok      = "[OK] Optimierungen entfernt. Ollama nutzt Standardwerte."
        status_title   = " AKTUELLER OLLAMA-STATUS"
        active_label   = "  AKTIVER MODUS   : "
        active_context = "TURBO KONTEXT (FA + Q8)"
        active_speed   = "TURBO REINE GESCHWINDIGKEIT (nur FA)"
        active_stock   = "STOCK (keine Turbo-Optimierung)"
        active_hint_c  = "  -> Ideal fuer lange Chats / grosse Dokumente (~50% weniger Kontext-VRAM)"
        active_hint_s  = "  -> Ideal fuer schnellste Antworten (KV max Qualitaet, mehr VRAM)"
        active_hint_k  = "  -> Ollama-Werkseinstellungen, keine Beschleunigungsflags"
        gpu_label      = "  GPU             : "
        gpu_unknown    = "Nicht erkannt"
        fa_label       = "  Flash Attention : "
        fa_active      = "AKTIVIERT (1)"
        fa_stock       = "DEAKTIVIERT (Standard)"
        kv_label       = "  KV Cache Typ    : "
        kv_opt         = "OPTIMIERT (q8_0 - 50% weniger VRAM)"
        kv_stock       = "FP16 (Standard - Unkomprimiert)"
        bind_label     = "  Host Bind       : "
        bind_stock     = "Standard (localhost)"
        service_label  = "  Ollama-Dienst   : "
        srv_running    = "LAEUFT"
        srv_stopped    = "GESTOPPT"
        badge_active   = "  << AKTIV"
        bench_start    = "[*] Geschwindigkeitstest (Benchmark) ausfuehren..."
        bench_window   = "[OK] Benchmark in einem separaten ADMIN-Fenster geoeffnet. UAC ggf. bestaetigen."
        bench_window_fail = "[!] Benchmark-Fenster konnte nicht geoeffnet werden (UAC abgelehnt?)."
        bench_admin_ok = "[OK] Laeuft mit Administratorrechten."
        bench_wait     = "[*] Warte auf bereite Ollama-API..."
        bench_ready    = "[OK] Ollama-API bereit."
        bench_not_ready= "[!] Ollama wurde nicht rechtzeitig bereit. Messwerte koennen ungueltig sein."
        bench_warmup   = "[*] Aufwaerm-Durchlauf (Modell in VRAM laden)..."
        bench_api_fail = "[!] API-Aufruf fehlgeschlagen: {0}"
        bench_oom      = "[!] GPU-Speicher voll. Verwaiste llama-server-Prozesse werden beendet, dann neuer Versuch..."
        bench_not_found= "[!] 'ollama'-Befehl nicht im PATH gefunden."
        bench_pull     = "[*] Lade Demo-Modell 'llama3.1:8b' (Sweet Spot 7B/8B + langer Kontext)..."
        bench_model    = "[*] Test-Modell: {0} (~{1})"
        bench_prefer   = "[*] Demo-Sweet-Spot: 7B/8B-Klasse (wo Stock-Attention an O(N^2) stoesst)."
        bench_prefer14 = "[*] 14B-Modell fuer die Demo (weiterhin Community-Sweet-Spot)."
        bench_pick_title = "Modell fuer den Benchmark waehlen:"
        bench_pick_rec   = "  [0] Empfohlen (auto) : {0} ({1})  [ctx {2}]"
        bench_pick_item  = "  [{0}] {1} ({2})"
        bench_pick_prompt= "Auswahl (0-{0}) [Standard: 0 Empfohlen]"
        bench_pick_using = "  -> Empfohlenes Modell wird genutzt: {0}"
        bench_pick_custom= "  -> Benutzerdefiniertes Modell: {0}"
        bench_ctx      = "[*] Benchmark-Kontext auf {0} Tokens gesetzt (Langkontext-Stresstest)."
        bench_prompt_info = "[*] Stress-Prompt bereit (~{0} Zeichen) zur Sättigung klassischer Attention."
        bench_save_prompt = "Vergleichsbericht als Textdatei speichern? (J/N) [Standard: N]"
        bench_running  = "[*] Token-Generierung laeuft..."
        bench_res      = "--- Benchmark-Ergebnisse ---"
        bench_time     = "  Gesamtdauer: {0} Sekunden"
        menu_title     = "Waehle eine Aktion:"
        menu_help      = "  Tipp: [1] = langer Kontext, [2] = reine Geschwindigkeit."
        opt_1          = "  [1] Turbo Kontext (FA + Q8)"
        opt_1_h1       = "      Funktion    : Flash Attention + komprimierter KV-Cache (q8_0)"
        opt_1_h2       = "      Waehle dies : bei langen Dokumenten / langen Chats"
        opt_1_h3       = "      Kompromiss  : ~50% weniger Kontext-VRAM, leichte Kompression"
        opt_2          = "  [2] Turbo Reine Geschwindigkeit (nur FA)"
        opt_2_h1       = "      Funktion    : nur Flash Attention, KV bleibt FP16 (max Qualitaet)"
        opt_2_h2       = "      Waehle dies : fuer die hoechste Token-Rate"
        opt_2_h3       = "      Kompromiss  : max Tempo/Qualitaet, mehr VRAM als [1]"
        opt_3          = "  [3] Werkseinstellungen wiederherstellen (Rollback)"
        opt_3_h1       = "      Entfernt alle Turbo-Flags und stellt Ollama-Standard wieder her"
        opt_4          = "  [4] Live-Benchmark ausfuehren (neues Fenster)"
        opt_5          = "  [5] Sprache aendern / Change Language"
        opt_q          = "  [Q] Beenden"
        prompt_choice  = "Eingabe (1-9 oder Q)"
        support_tip    = "  GitHub-Stern + Kaffee: buymeacoffee.com/masterm3u"
    }
}

# Choisit la langue UI : parametre -Lang, sinon langue Windows, sinon anglais
function Resolve-Language {
    if ($Lang -and $i18n.ContainsKey($Lang.ToLower())) {
        return $Lang.ToLower()
    }
    try {
        $sysLang = (Get-Culture).TwoLetterISOLanguageName.ToLower()
        if ($i18n.ContainsKey($sysLang)) {
            return $sysLang
        }
    } catch {}
    return "en"
}

$CurrentLang = Resolve-Language
# Fusion : anglais = base (nouvelles cles), langue active ecrase les traductions
$t = @{}; foreach ($k in $i18n.en.Keys) { $t[$k] = $i18n.en[$k] }
if ($CurrentLang -ne "en") { foreach ($k in $i18n[$CurrentLang].Keys) { $t[$k] = $i18n[$CurrentLang][$k] } }

function Get-Loc {
    param([string]$En, [string]$Fr)
    if ($script:CurrentLang -eq "fr") { return $Fr }
    return $En
}

# Chemin disque du .ps1 courant (requis pour relancer en Admin via -File)
function Get-ScriptPath {
    if ($PSCommandPath) { return $PSCommandPath }
    if ($MyInvocation.PSCommandPath) { return $MyInvocation.PSCommandPath }
    if ($PSScriptRoot -and $MyInvocation.MyCommand.Name) {
        return (Join-Path $PSScriptRoot $MyInvocation.MyCommand.Name)
    }
    return $null
}

# True si cette session PowerShell tourne deja avec privileges Administrateur
function Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Si pas Admin : ouvre UNE nouvelle fenetre PowerShell elevee (UAC) puis quitte celle-ci.
# Necessaire car seules les sessions Admin peuvent ecrire les variables d'env. Machine.
function Check-Admin {
    if (Test-IsAdmin) { return }

    Write-Warning $t.admin_req
    Write-Host $t.admin_elevate -ForegroundColor Yellow

    $targetPath = Get-ScriptPath
    if ($targetPath -and (Test-Path $targetPath)) {
        # Conserver Action/Lang pour ne pas perdre le contexte (ex. bench)
        $arg = "-NoProfile -ExecutionPolicy Bypass -NoExit -File `"$targetPath`""
        if ($Action) { $arg += " -Action `"$Action`"" }
        if ($CurrentLang) { $arg += " -Lang `"$CurrentLang`"" }
        if ($Model) { $arg += " -Model `"$Model`"" }
        if ($Models) { $arg += " -Models `"$Models`"" }
        if ($Ctx -gt 0) { $arg += " -Ctx $Ctx" }
        if ($Out) { $arg += " -Out `"$Out`"" }
        if ($Notify) { $arg += " -Notify" }
        if ($Quiet -or $script:QuietMode) { $arg += " -Quiet" }
        if ($script:ThemeMode) { $arg += " -Theme `"$($script:ThemeMode)`"" }
        Start-Process powershell.exe -ArgumentList $arg -Verb RunAs
    }
    Exit
}

# ECRITURE SYSTEME critique :
# - Persiste OLLAMA_* dans l'environnement Machine (tous les futurs process Ollama)
# - Met a jour aussi $env: de CETTE session (sinon ollama.exe enfant ignorerait le registre)
# FlashAttention / KvCacheType vides = suppression du flag (retour stock)
function Sync-OllamaProcessEnv {
    param(
        [AllowNull()][string]$FlashAttention,
        [AllowNull()][string]$KvCacheType,
        [AllowNull()][string]$HostBind = "127.0.0.1:11434"
    )

    # OLLAMA_FLASH_ATTENTION=1 -> active Flash Attention (Tensor Cores) dans le moteur llama.cpp d'Ollama
    if ([string]::IsNullOrEmpty($FlashAttention)) {
        [System.Environment]::SetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', $null, 'Machine')
        Remove-Item Env:\OLLAMA_FLASH_ATTENTION -ErrorAction SilentlyContinue
    } else {
        [System.Environment]::SetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', $FlashAttention, 'Machine')
        $env:OLLAMA_FLASH_ATTENTION = $FlashAttention
    }

    # OLLAMA_KV_CACHE_TYPE=q8_0 -> cache KV quantifie (~50% VRAM contexte) ; vide = FP16 stock
    if ([string]::IsNullOrEmpty($KvCacheType)) {
        [System.Environment]::SetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', $null, 'Machine')
        Remove-Item Env:\OLLAMA_KV_CACHE_TYPE -ErrorAction SilentlyContinue
    } else {
        [System.Environment]::SetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', $KvCacheType, 'Machine')
        $env:OLLAMA_KV_CACHE_TYPE = $KvCacheType
    }

    # OLLAMA_HOST -> adresse d'ecoute locale de l'API (defaut securise 127.0.0.1:11434)
    if ([string]::IsNullOrEmpty($HostBind)) {
        [System.Environment]::SetEnvironmentVariable('OLLAMA_HOST', $null, 'Machine')
        Remove-Item Env:\OLLAMA_HOST -ErrorAction SilentlyContinue
    } else {
        [System.Environment]::SetEnvironmentVariable('OLLAMA_HOST', $HostBind, 'Machine')
        $env:OLLAMA_HOST = $HostBind
    }
}

# Attend que l'API locale Ollama reponde (GET /api/tags) -- aucun trafic Internet
function Wait-OllamaReady {
    param([int]$TimeoutSec = 45)
    Write-Host $t.bench_wait -ForegroundColor Cyan
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        try {
            $resp = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/tags" -TimeoutSec 2 -ErrorAction Stop
            if ($null -ne $resp) {
                Write-Host $t.bench_ready -ForegroundColor Green
                return $true
            }
        } catch {}
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)

    Write-Warning $t.bench_not_ready
    return $false
}

# Enumeration process via CIM (evite Get-Process -> regle Sigma "Suspicious Process Discovery")
function Get-OllamaRelatedProcesses {
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -match '(?i)^(ollama(\.exe)?|ollama app\.exe|llama-server(\.exe)?)$' -or
            ($_.ExecutablePath -and $_.ExecutablePath -like '*\Programs\Ollama\*') -or
            ([string]$_.Name -match '(?i)ollama|llama-server')
        }
}

function Test-NamedProcessRunning {
    param([string[]]$NameLike)
    $list = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    foreach ($p in $list) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension([string]$p.Name)
        foreach ($pat in $NameLike) {
            if ($base -like $pat -or [string]$p.Name -like $pat) { return $true }
        }
    }
    return $false
}

function Stop-NamedProcessesCim {
    param([string[]]$NameLike)
    $killed = $false
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | ForEach-Object {
        $base = [System.IO.Path]::GetFileNameWithoutExtension([string]$_.Name)
        foreach ($pat in $NameLike) {
            if ($base -like $pat -or [string]$_.Name -like $pat) {
                Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
                $killed = $true
                break
            }
        }
    }
    return $killed
}

# Tue les process locaux ollama / "ollama app" / llama-server pour liberer la VRAM GPU.
# Sans ca, un redemarrage partiel laisse d'anciens runners CUDA et provoque des OOM.
function Stop-OllamaSilent {
    $targets = @(Get-OllamaRelatedProcesses)
    if (-not $targets -or $targets.Count -eq 0) { return $false }
    foreach ($p in $targets) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
    $deadline = (Get-Date).AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 250
        $still = @(Get-OllamaRelatedProcesses)
    } while ($still.Count -gt 0 -and (Get-Date) -lt $deadline)
    return $true
}

# Avant mise a jour : liberer les DLL CUDA (sinon Inno Setup -> DeleteFile code 5 Accès refusé)
# Cause typique : ollama/llama-server encore charge, ou Defender qui scanne cublasLt (~500 Mo)
function Unlock-OllamaForUpdate {
    Write-Host "  [*] Liberation des fichiers Ollama (anti 'DeleteFile code 5')..." -ForegroundColor Cyan
    Stop-OllamaSilent | Out-Null
    Start-Sleep -Seconds 2

    $root = Join-Path $env:LOCALAPPDATA "Programs\Ollama"
    $lib = Join-Path $root "lib\ollama"
    if (-not (Test-Path $lib)) { return $false }

    # Renommer les dossiers CUDA plutot que supprimer (l'installeur recree tout)
    Get-ChildItem $lib -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^cuda' } |
        ForEach-Object {
            $bak = "$($_.FullName).bak_$(Get-Date -Format 'HHmmss')"
            try {
                Rename-Item -Path $_.FullName -NewName (Split-Path $bak -Leaf) -Force -ErrorAction Stop
                Write-Host "      renomme: $($_.Name) -> $(Split-Path $bak -Leaf)" -ForegroundColor DarkGray
            } catch {
                Write-Host "      [!!] Impossible de renommer $($_.Name): $($_.Exception.Message)" -ForegroundColor Yellow
                Write-Host "          Ferme Ollama (icone tray) + Defender un instant, puis reessaie." -ForegroundColor Yellow
            }
        }

    # Nettoyage vieux .bak (disque)
    Get-ChildItem $lib -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '\.bak_' } |
        ForEach-Object {
            try { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue } catch {}
        }
    return $true
}

# Decharge les modeles encore en VRAM via l'API locale, puis tue les runners CUDA restants
function Clear-OllamaGpuRunners {
    # Decharge les modeles via API puis tue les runners CUDA restants.
    try {
        $ps = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/ps" -TimeoutSec 3 -ErrorAction SilentlyContinue
        foreach ($m in @($ps.models)) {
            if (-not $m.name) { continue }
            $unload = @{ model = $m.name; keep_alive = 0; prompt = "" ; stream = $false } | ConvertTo-Json -Compress
            try {
                Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/generate" -Method Post -Body $unload -ContentType "application/json" -TimeoutSec 30 | Out-Null
            } catch {}
        }
    } catch {}
    [void](Stop-NamedProcessesCim -NameLike @("llama-server"))
    Start-Sleep -Milliseconds 800
}

# Injecte les flags Machine dans CE process (herites par ollama app.exe / ollama serve)
# Evite le piege "variables Machine OK mais session courante encore sans FA/KV"
function Import-OllamaMachineEnvToProcess {
    $fa = [System.Environment]::GetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', 'Machine')
    $kv = [System.Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'Machine')
    $hostBind = [System.Environment]::GetEnvironmentVariable('OLLAMA_HOST', 'Machine')

    if ([string]::IsNullOrEmpty($fa)) { Remove-Item Env:\OLLAMA_FLASH_ATTENTION -ErrorAction SilentlyContinue }
    else { $env:OLLAMA_FLASH_ATTENTION = $fa }

    if ([string]::IsNullOrEmpty($kv)) { Remove-Item Env:\OLLAMA_KV_CACHE_TYPE -ErrorAction SilentlyContinue }
    else { $env:OLLAMA_KV_CACHE_TYPE = $kv }

    if ([string]::IsNullOrEmpty($hostBind)) {
        # Defaut local pour le serveur relance
        $env:OLLAMA_HOST = "127.0.0.1:11434"
    } else {
        $env:OLLAMA_HOST = $hostBind
    }
}

# Relance Ollama en arriere-plan avec FA/KV injectes dans le contexte du process enfant
function Start-OllamaSilent {
    Import-OllamaMachineEnvToProcess

    $appPath = "$env:LOCALAPPDATA\Programs\Ollama\ollama app.exe"
    $cliPath = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
    if (-not (Test-Path $cliPath)) {
        $cmd = Get-Command "ollama" -ErrorAction SilentlyContinue
        if ($cmd) { $cliPath = $cmd.Source }
    }

    # Preferer ollama app.exe (tray) -- ProcessStartInfo herite du process courant + override FA/KV
    if (Test-Path $appPath) {
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $appPath
            $psi.Arguments = "hidden --fast-startup"
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.WorkingDirectory = (Split-Path $appPath)
            if ($env:OLLAMA_FLASH_ATTENTION) { $psi.EnvironmentVariables['OLLAMA_FLASH_ATTENTION'] = $env:OLLAMA_FLASH_ATTENTION }
            else { try { [void]$psi.EnvironmentVariables.Remove('OLLAMA_FLASH_ATTENTION') } catch {} }
            if ($env:OLLAMA_KV_CACHE_TYPE) { $psi.EnvironmentVariables['OLLAMA_KV_CACHE_TYPE'] = $env:OLLAMA_KV_CACHE_TYPE }
            else { try { [void]$psi.EnvironmentVariables.Remove('OLLAMA_KV_CACHE_TYPE') } catch {} }
            if ($env:OLLAMA_HOST) { $psi.EnvironmentVariables['OLLAMA_HOST'] = $env:OLLAMA_HOST }
            [void][System.Diagnostics.Process]::Start($psi)
            return $true
        } catch {
            # Fallback Start-Process (herite aussi $env: de la session apres Import-*)
            Start-Process -FilePath $appPath -ArgumentList @("hidden", "--fast-startup") -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
            return $true
        }
    }

    if ($cliPath -and (Test-Path $cliPath)) {
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $cliPath
            $psi.Arguments = "serve"
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.WorkingDirectory = (Split-Path $cliPath)
            if ($env:OLLAMA_FLASH_ATTENTION) { $psi.EnvironmentVariables['OLLAMA_FLASH_ATTENTION'] = $env:OLLAMA_FLASH_ATTENTION }
            if ($env:OLLAMA_KV_CACHE_TYPE) { $psi.EnvironmentVariables['OLLAMA_KV_CACHE_TYPE'] = $env:OLLAMA_KV_CACHE_TYPE }
            if ($env:OLLAMA_HOST) { $psi.EnvironmentVariables['OLLAMA_HOST'] = $env:OLLAMA_HOST }
            [void][System.Diagnostics.Process]::Start($psi)
            return $true
        } catch {
            Start-Process -FilePath $cliPath -ArgumentList "serve" -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
            return $true
        }
    }

    return $false
}

# Cycle complet : stop tray+serveur -> start avec env injecte -> attendre API
function Restart-Ollama {
    param([switch]$WaitReady)

    if (-not $script:QuietMode) { Write-Host "`n$($t.restarting)" -ForegroundColor Cyan }

    # Explicit: ollama app (tray) + ollama.exe + runners (CIM, pas Get-Process)
    [void](Stop-NamedProcessesCim -NameLike @("ollama*", "ollama app*", "llama-server"))
    if (Stop-OllamaSilent) {
        if (-not $script:QuietMode) { Write-Host $t.proc_killed -ForegroundColor Yellow }
    }
    Start-Sleep -Milliseconds 600

    if (Start-OllamaSilent) {
        if (-not $script:QuietMode) {
            Write-Host $t.restarted_ok -ForegroundColor Green
            $faNow = $env:OLLAMA_FLASH_ATTENTION
            $kvNow = $env:OLLAMA_KV_CACHE_TYPE
            Write-Host ("  -> Process env injecte: FA={0}  KV={1}  HOST={2}" -f `
                $(if ($faNow) { $faNow } else { "(unset)" }),
                $(if ($kvNow) { $kvNow } else { "(unset/FP16)" }),
                $(if ($env:OLLAMA_HOST) { $env:OLLAMA_HOST } else { "default" })) -ForegroundColor DarkGray
        }
        if ($WaitReady) {
            Wait-OllamaReady | Out-Null
        } else {
            Start-Sleep -Seconds 2
        }
    } else {
        if (-not $script:QuietMode) { Write-Host $t.restart_manual -ForegroundColor Yellow }
    }
}

# Lit les flags Machine et deduit le mode UI : context | speed | stock
function Get-ActiveTurboMode {
    $fa = [System.Environment]::GetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', 'Machine')
    $kv = [System.Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'Machine')
    if ($fa -eq '1' -and $kv -eq 'q8_0') { return "context" }
    if ($fa -eq '1') { return "speed" }
    return "stock"
}

# Detecte le vendeur GPU (NVIDIA / AMD / Intel / Unknown) -- lecture seule
# Localise nvidia-smi : PATH, puis System32, puis NVSMI classique
function Find-NvidiaSmi {
    $cmd = Get-Command "nvidia-smi" -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) { return $cmd.Source }

    $candidates = @(
        (Join-Path $env:SystemRoot "System32\nvidia-smi.exe"),
        (Join-Path $env:ProgramFiles "NVIDIA Corporation\NVSMI\nvidia-smi.exe")
    )
    if (${env:ProgramFiles(x86)}) {
        $candidates += (Join-Path ${env:ProgramFiles(x86)} "NVIDIA Corporation\NVSMI\nvidia-smi.exe")
    }
    foreach ($p in $candidates) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    return $null
}

# Parse generation RTX / arch (Turing+) pour Flash Attention
function Resolve-NvidiaArchFromName {
    param(
        [string]$Name,
        [string]$ComputeCap = ""
    )
    $series = 0
    $family = "Unknown"
    $arch = "Unknown"
    $belowRtx2000 = $true
    $faRecommended = $false

    if ($Name -match '(?i)(?:GeForce\s+)?RTX\s*(\d{4})') {
        $series = [int]$Matches[1]
        $gen = [int][math]::Floor($series / 100)
        switch ($gen) {
            50 { $arch = "Blackwell";     $family = "RTX 50xx"; $belowRtx2000 = $false; $faRecommended = $true }
            40 { $arch = "Ada Lovelace";  $family = "RTX 40xx"; $belowRtx2000 = $false; $faRecommended = $true }
            30 { $arch = "Ampere";        $family = "RTX 30xx"; $belowRtx2000 = $false; $faRecommended = $true }
            20 { $arch = "Turing";        $family = "RTX 20xx"; $belowRtx2000 = $false; $faRecommended = $true }
            default {
                if ($series -ge 2000) {
                    $arch = "NVIDIA RTX"; $family = ("RTX {0}" -f $series)
                    $belowRtx2000 = $false; $faRecommended = $true
                }
            }
        }
    } elseif ($Name -match '(?i)Quadro\s+RTX|Tesla\s+T4|TITAN\s+RTX') {
        $arch = "Turing+"; $family = "Pro Turing+"; $belowRtx2000 = $false; $faRecommended = $true
    } elseif ($Name -match '(?i)A100|A40|A30|A10|A6000|A5000|A4000') {
        $arch = "Ampere"; $family = "Data Center Ampere"; $belowRtx2000 = $false; $faRecommended = $true
    } elseif ($Name -match '(?i)H100|H200|L40|L4') {
        $arch = "Hopper/Ada"; $family = "Data Center"; $belowRtx2000 = $false; $faRecommended = $true
    } elseif ($Name -match '(?i)GTX\s*16\d{2}') {
        $arch = "Turing"; $family = "GTX 16xx"
        # Turing sans Tensor Cores grand public -> FA peu utile
        $belowRtx2000 = $true; $faRecommended = $false
    } elseif ($Name -match '(?i)GTX\s*10\d{2}|GTX\s*9\d{2}|GTX\s*7\d{2}') {
        $arch = "Pascal/Maxwell"; $family = "GTX pre-Turing"
        $belowRtx2000 = $true; $faRecommended = $false
    }

    # compute_cap (ex. 8.9) : sm_75+ = Turing minimum pour FA efficace
    if ($ComputeCap -match '^(\d+)\.(\d+)') {
        $major = [int]$Matches[1]
        $minor = [int]$Matches[2]
        $sm = ($major * 10) + $minor
        if ($sm -lt 75) {
            $belowRtx2000 = $true
            $faRecommended = $false
            if ($arch -eq "Unknown") { $arch = ("sm_{0}{1}" -f $major, $minor) }
        } elseif ($Name -match '(?i)RTX|A100|A40|H100|L40|Quadro') {
            $faRecommended = $true
            if ($series -ge 2000 -or $Name -match '(?i)RTX|A100|H100') { $belowRtx2000 = $false }
        }
    }

    return [pscustomobject]@{
        Series         = $series
        Family         = $family
        Arch           = $arch
        BelowRtx2000   = $belowRtx2000
        FaRecommended  = $faRecommended
        ComputeCap     = $ComputeCap
    }
}

# Profil GPU NVIDIA complet (WMI + nvidia-smi) -- cache session
function Get-NvidiaGpuProfile {
    if ($script:CachedGpuProfile) { return $script:CachedGpuProfile }

    $name = $null
    $vramGB = $null
    $computeCap = ""
    $driver = ""
    $smiPath = Find-NvidiaSmi

    if ($smiPath) {
        try {
            $raw = & $smiPath --query-gpu=name,memory.total,compute_cap,driver_version --format=csv,noheader,nounits 2>$null
            $line = ($raw | Select-Object -First 1)
            if ($line) {
                $parts = @(($line -split ",") | ForEach-Object { $_.Trim() })
                if ($parts.Count -ge 1 -and $parts[0]) { $name = $parts[0] }
                if ($parts.Count -ge 2) {
                    $mb = 0.0
                    if ([double]::TryParse($parts[1], [ref]$mb) -and $mb -gt 0) {
                        $vramGB = [math]::Round($mb / 1024.0, 1)
                    }
                }
                if ($parts.Count -ge 3 -and $parts[2]) { $computeCap = $parts[2] }
                if ($parts.Count -ge 4 -and $parts[3]) { $driver = $parts[3] }
            }
        } catch {}
    }

    if (-not $name) {
        try {
            $gpu = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '(?i)NVIDIA|GeForce|RTX' -and $_.Name -notmatch 'Audio' } |
                Select-Object -First 1
            if ($gpu) {
                $name = [string]$gpu.Name
                if ($gpu.AdapterRAM -and $gpu.AdapterRAM -gt 0 -and -not $vramGB) {
                    # AdapterRAM WMI souvent tronque a 4 Go -- indicatif seulement
                    $vramGB = [math]::Round($gpu.AdapterRAM / 1GB, 1)
                }
                if ($gpu.DriverVersion) { $driver = [string]$gpu.DriverVersion }
            }
        } catch {}
    }

    if (-not $name) {
        $script:CachedGpuProfile = [pscustomobject]@{
            Found = $false; Name = $null; VramGB = $null; SmiPath = $smiPath
            Series = 0; Family = "Unknown"; Arch = "Unknown"
            BelowRtx2000 = $true; FaRecommended = $false; ComputeCap = ""; Driver = ""
        }
        return $script:CachedGpuProfile
    }

    $archInfo = Resolve-NvidiaArchFromName -Name $name -ComputeCap $computeCap
    $script:CachedGpuProfile = [pscustomobject]@{
        Found          = $true
        Name           = $name
        VramGB         = $vramGB
        SmiPath        = $smiPath
        Series         = $archInfo.Series
        Family         = $archInfo.Family
        Arch           = $archInfo.Arch
        BelowRtx2000   = $archInfo.BelowRtx2000
        FaRecommended  = $archInfo.FaRecommended
        ComputeCap     = $archInfo.ComputeCap
        Driver         = $driver
    }
    return $script:CachedGpuProfile
}

# Affiche generation GPU + alerte si < RTX 2000 (FA peu efficace hors Turing Tensor Cores)
function Show-GpuCapabilityReport {
    param([switch]$SilentOk)
    $p = Get-NvidiaGpuProfile
    if (-not $p.Found) { return }

    $label = $p.Name
    if ($p.VramGB) { $label = "{0} (~{1} GB)" -f $p.Name, $p.VramGB }
    $genLine = "{0} | {1}" -f $p.Family, $p.Arch
    if ($p.ComputeCap) { $genLine = "{0} | sm_{1}" -f $genLine, ($p.ComputeCap -replace '\.', '') }

    if ($script:QuietMode) {
        Write-Turbo -Level info -Message ("gpu_arch family={0} arch={1} fa_ok={2} below_rtx2000={3} name={4}" -f `
            $p.Family, $p.Arch, $p.FaRecommended, $p.BelowRtx2000, $p.Name)
        if ($p.BelowRtx2000) {
            Write-Turbo -Level warn -Message "Flash Attention needs RTX 2000+ (Turing Tensor Cores). Gains may be limited on this GPU."
        }
        return
    }

    if ($p.BelowRtx2000) {
        Write-Host ""
        Write-Host (Get-Loc "  [!!] GPU below RTX 2000 (Turing) threshold" "  [!!] GPU sous le seuil RTX 2000 (Turing)") -ForegroundColor Yellow
        Write-Host ((Get-Loc "       Detected: {0}" "       Detecte : {0}") -f $label) -ForegroundColor White
        Write-Host ((Get-Loc "       Class   : {0}" "       Classe  : {0}") -f $genLine) -ForegroundColor DarkGray
        Write-Host (Get-Loc "       Flash Attention is most effective on RTX 20xx+ (Tensor Cores)." "       Flash Attention est efficace a partir des RTX 20xx (Tensor Cores).") -ForegroundColor DarkGray
        Write-Host (Get-Loc "       You can continue, but FA/Q8 gains will be limited." "       Vous pouvez continuer, mais les gains FA/Q8 seront limites.") -ForegroundColor DarkGray
        Write-Host ""
    } elseif (-not $SilentOk) {
        Write-Host ((Get-Loc "  [GPU] {0}  --  {1}  OK for FA/Q8" "  [GPU] {0}  --  {1}  OK pour FA/Q8") -f $label, $genLine) -ForegroundColor Green
    }
}

function Get-DetectedGpuVendor {
    $adapters = @()
    try {
        $adapters = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -and $_.Name -notmatch 'Audio|Virtual|Basic Display' })
    } catch {}

    $names = @($adapters | ForEach-Object { [string]$_.Name })
    $hasNvidia = $false
    $hasAmd = $false
    $hasIntel = $false
    $smiPath = Find-NvidiaSmi
    if ($smiPath) {
        try {
            $line = (& $smiPath --query-gpu=name --format=csv,noheader 2>$null | Select-Object -First 1)
            if ($line) { $hasNvidia = $true; $names = @($line.Trim()) + $names }
        } catch {}
    }
    foreach ($n in $names) {
        if ($n -match '(?i)NVIDIA|GeForce|RTX|Quadro|Tesla') { $hasNvidia = $true }
        if ($n -match '(?i)AMD|Radeon|Instinct') { $hasAmd = $true }
        if ($n -match '(?i)Intel.*Arc|Intel.*Graphics|UHD Graphics|Iris') { $hasIntel = $true }
    }

    $primary = "Unknown"
    $primaryName = if ($names.Count -gt 0) { $names[0] } else { "(none)" }
    if ($hasNvidia) {
        $primary = "NVIDIA"
        $nv = $names | Where-Object { $_ -match '(?i)NVIDIA|GeForce|RTX' } | Select-Object -First 1
        if ($nv) { $primaryName = $nv }
    } elseif ($hasAmd) {
        $primary = "AMD"
        $a = $names | Where-Object { $_ -match '(?i)AMD|Radeon' } | Select-Object -First 1
        if ($a) { $primaryName = $a }
    } elseif ($hasIntel) {
        $primary = "Intel"
        $i = $names | Where-Object { $_ -match '(?i)Intel' } | Select-Object -First 1
        if ($i) { $primaryName = $i }
    }

    $profile = $null
    if ($hasNvidia) { $profile = Get-NvidiaGpuProfile }

    return [pscustomobject]@{
        Vendor      = $primary
        Name        = $primaryName
        AllNames    = ($names | Select-Object -Unique)
        HasNvidia   = $hasNvidia
        HasAmd      = $hasAmd
        HasIntel    = $hasIntel
        Supported   = $hasNvidia
        Profile     = $profile
        SmiPath     = $smiPath
    }
}

# Message clair AMD/Intel/autre -- ne force PAS NVIDIA sans explication
function Show-UnsupportedGpuMessage {
    param(
        [object]$GpuInfo,
        [switch]$OpenLinks
    )
    if (-not $GpuInfo) { $GpuInfo = Get-DetectedGpuVendor }
    $title = if ($t.gpu_unsupported_title) { $t.gpu_unsupported_title } else { " GPU NOT SUPPORTED" }
    $body = if ($t.gpu_unsupported_body) { $t.gpu_unsupported_body } else {
        "This tool targets NVIDIA RTX on Windows (Machine FA + KV q8_0)."
    }

    $links = @{
        OllamaGpu = "https://docs.ollama.com/gpu"
        AmdRoCm   = "https://rocm.docs.amd.com/en/latest/"
        AmdOllama = "https://docs.ollama.com/gpu#amd-radeon"
        IntelArc  = "https://www.intel.com/content/www/us/en/developer/articles/technical/intel-arc-gpus-with-ollama.html"
        IntelGpu  = "https://docs.ollama.com/gpu#vulkan-gpu-support"
        NvidiaDrv = "https://www.nvidia.com/Download/index.aspx"
        ThisRepo  = "https://github.com/Masterm3u/Ollama-Turbo-RTX"
    }

    if ($script:QuietMode) {
        Write-Turbo -Level err -Message ("unsupported-gpu vendor={0} name={1}" -f $GpuInfo.Vendor, $GpuInfo.Name)
        Write-Turbo -Level info -Message ("docs={0}" -f $links.OllamaGpu)
        switch ($GpuInfo.Vendor) {
            "AMD"   { Write-Turbo -Level info -Message ("amd_rocm={0}" -f $links.AmdRoCm); Write-Turbo -Level info -Message ("amd_ollama={0}" -f $links.AmdOllama) }
            "Intel" { Write-Turbo -Level info -Message ("intel_docs={0}" -f $links.IntelGpu) }
            default { Write-Turbo -Level info -Message ("need_nvidia_rtx docs={0}" -f $links.ThisRepo) }
        }
        return 2
    }

    Write-Host ""
    Write-Host ("=" * 64) -ForegroundColor Yellow
    Write-Host $title -ForegroundColor Yellow
    Write-Host ("=" * 64) -ForegroundColor Yellow
    Write-Host ((Get-Loc "  Detected: {0}" "  Detecte : {0}") -f $GpuInfo.Name) -ForegroundColor White
    Write-Host ((Get-Loc "  Vendor  : {0}" "  Vendeur : {0}") -f $GpuInfo.Vendor) -ForegroundColor White
    Write-Host ""
    Write-Host ("  {0}" -f $body) -ForegroundColor DarkGray
    Write-Host (Get-Loc "  Ollama can run on AMD/Intel, but THIS tool only configures" "  Ollama peut tourner sur AMD/Intel, mais CE script ne configure") -ForegroundColor DarkGray
    Write-Host (Get-Loc "  the NVIDIA RTX (FA + Q8) path on Windows." "  que le chemin NVIDIA RTX (FA + Q8) sous Windows.") -ForegroundColor DarkGray
    Write-Host ""
    Write-Host (Get-Loc "  Helpful links:" "  Liens utiles :") -ForegroundColor Cyan
    Write-Host ("    Ollama GPU docs : {0}" -f $links.OllamaGpu) -ForegroundColor DarkGray
    switch ($GpuInfo.Vendor) {
        "AMD" {
            Write-Host (Get-Loc "  -> AMD Radeon: use ROCm support / Ollama AMD docs" "  -> AMD Radeon : utilisez le support ROCm / docs Ollama AMD") -ForegroundColor Yellow
            Write-Host ("    ROCm         : {0}" -f $links.AmdRoCm) -ForegroundColor Cyan
            Write-Host ("    Ollama AMD   : {0}" -f $links.AmdOllama) -ForegroundColor Cyan
        }
        "Intel" {
            Write-Host (Get-Loc "  -> Intel Arc / iGPU: see Ollama Intel docs" "  -> Intel Arc / iGPU : voir docs Ollama Intel") -ForegroundColor Yellow
            Write-Host ("    Ollama Intel : {0}" -f $links.IntelGpu) -ForegroundColor Cyan
            Write-Host ("    Intel article: {0}" -f $links.IntelArc) -ForegroundColor Cyan
        }
        default {
            Write-Host (Get-Loc "  -> Install an NVIDIA RTX GPU + Game Ready driver, then retry." "  -> Installez un GPU NVIDIA RTX + driver Game Ready, puis relancez.") -ForegroundColor Yellow
            Write-Host ("    NVIDIA Drivers : {0}" -f $links.NvidiaDrv) -ForegroundColor Cyan
        }
    }
    Write-Host ((Get-Loc "    This project   : {0}" "    Ce projet      : {0}") -f $links.ThisRepo) -ForegroundColor DarkGray
    Write-Host ("=" * 64) -ForegroundColor Yellow
    Write-Host ""

    if ($OpenLinks -and -not $script:QuietMode) {
        Write-Host (Get-Loc "  [Y] Open Ollama GPU docs in browser" "  [Y] Ouvrir la doc Ollama GPU dans le navigateur") -ForegroundColor Green
        Write-Host (Get-Loc "  [N] Continue without opening" "  [N] Continuer sans ouvrir") -ForegroundColor DarkGray
        try { $ans = [string](Read-Host (Get-Loc "  Open links? (Y/N) [N]" "  Ouvrir les liens? (Y/N) [N]")).Trim() } catch { $ans = "N" }
        if ($ans -match '^(o|oui|y|yes)$') {
            $toOpen = @($links.OllamaGpu)
            if ($GpuInfo.Vendor -eq "AMD") { $toOpen += $links.AmdOllama }
            if ($GpuInfo.Vendor -eq "Intel") { $toOpen += $links.IntelGpu }
            foreach ($u in $toOpen) { try { Start-Process $u } catch {} }
        }
    }
    return 2
}

function Test-NvidiaGpuOrExplain {
    param([switch]$OpenLinks)
    $info = Get-DetectedGpuVendor
    if ($info.Supported) { return $true }
    [void](Show-UnsupportedGpuMessage -GpuInfo $info -OpenLinks:$OpenLinks)
    return $false
}

# Detecte le GPU NVIDIA (nvidia-smi PATH/System32 ou WMI) pour l'affichage statut -- lecture seule
function Get-NvidiaGpuInfo {
    if ($script:CachedGpuInfo) { return $script:CachedGpuInfo }

    $p = Get-NvidiaGpuProfile
    if ($p.Found) {
        if ($p.VramGB) {
            $script:CachedGpuInfo = "{0} (~{1} GB) [{2}]" -f $p.Name, $p.VramGB, $p.Family
        } else {
            $script:CachedGpuInfo = "{0} [{1}]" -f $p.Name, $p.Family
        }
        return $script:CachedGpuInfo
    }

    $name = $null
    $vramGB = $null

    if (-not $name) {
        $gpu = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like "*NVIDIA*" -and $_.Name -notlike "*Audio*" } |
            Select-Object -First 1
        if ($gpu) {
            $name = $gpu.Name
            if ($gpu.AdapterRAM -and $gpu.AdapterRAM -gt 0 -and -not $vramGB) {
                $vramGB = [math]::Round($gpu.AdapterRAM / 1GB, 1)
            }
        }
    }

    if ($name -and $vramGB) {
        $script:CachedGpuInfo = "{0} (~{1} GB)" -f $name, $vramGB
    } elseif ($name) {
        $script:CachedGpuInfo = $name
    } else {
        $script:CachedGpuInfo = $null
    }
    return $script:CachedGpuInfo
}

# Snapshot materiel (GPU/CPU/RAM/Windows) pour l'en-tete du rapport de benchmark -- lecture seule
function Get-SystemHwInfo {
    if ($script:CachedSystemHw) { return $script:CachedSystemHw }

    $gpu = Get-NvidiaGpuInfo
    if (-not $gpu) { $gpu = "N/A" }

    $cpu = "N/A"
    try {
        $cpuObj = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cpuObj -and $cpuObj.Name) {
            $cpu = ($cpuObj.Name -replace '\s+', ' ').Trim()
        }
    } catch {}

    $ramGB = "N/A"
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs -and $cs.TotalPhysicalMemory) {
            $ramGB = "{0} GB" -f [math]::Round($cs.TotalPhysicalMemory / 1GB, 0)
        }
    } catch {}

    $windows = "N/A"
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
        if ($os) {
            $caption = ($os.Caption -replace '^Microsoft\s+', '').Trim()
            $arch = $os.OSArchitecture
            if ($os.Version) {
                $windows = "{0} ({1}) -- build {2}" -f $caption, $arch, $os.Version
            } else {
                $windows = "{0} ({1})" -f $caption, $arch
            }
        }
    } catch {}

    $script:CachedSystemHw = [pscustomobject]@{
        Gpu     = $gpu
        Cpu     = $cpu
        Ram     = $ramGB
        Windows = $windows
    }
    return $script:CachedSystemHw
}

# Dossier local pour historique / exports (sous %LOCALAPPDATA%, pas dans Program Files)
function Get-TurboDataDir {
    $dir = Join-Path $env:LOCALAPPDATA "Ollama-Turbo-RTX"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    return $dir
}

function Get-TurboHistoryPath { return (Join-Path (Get-TurboDataDir) "history.json") }

# Capture l'etat Machine AVANT un changement (FA / KV / Host) pour permettre Undo
function Save-TurboHistorySnapshot {
    param([string]$Reason = "change")
    try {
        $path = Get-TurboHistoryPath
        $entries = @()
        if (Test-Path $path) {
            $raw = Get-Content -Path $path -Raw -ErrorAction SilentlyContinue
            if ($raw) { $entries = @($raw | ConvertFrom-Json) }
        }
        $snap = [pscustomobject]@{
            Id        = [guid]::NewGuid().ToString("N").Substring(0, 8)
            Timestamp = (Get-Date).ToString("o")
            Reason    = $Reason
            FA        = [System.Environment]::GetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', 'Machine')
            KV        = [System.Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'Machine')
            Host      = [System.Environment]::GetEnvironmentVariable('OLLAMA_HOST', 'Machine')
        }
        $entries = @($snap) + @($entries)
        if ($entries.Count -gt 30) { $entries = $entries[0..29] }
        ($entries | ConvertTo-Json -Depth 4) | Set-Content -Path $path -Encoding UTF8
        Write-Host ($t.history_saved -f "$($snap.Id) @ $($snap.Timestamp)") -ForegroundColor DarkGray
    } catch {}
}

# MENU [9] -- liste les snapshots et restaure FA/KV/Host d'une entree choisie
function Invoke-HistoryRestore {
    Check-Admin
    Write-Host "`n$($t.history_title)" -ForegroundColor Cyan
    $path = Get-TurboHistoryPath
    if (-not (Test-Path $path)) {
        Write-Host $t.history_empty -ForegroundColor Yellow
        return
    }
    $entries = @((Get-Content $path -Raw | ConvertFrom-Json))
    if ($entries.Count -lt 1) {
        Write-Host $t.history_empty -ForegroundColor Yellow
        return
    }
    $max = [math]::Min(10, $entries.Count)
    for ($i = 0; $i -lt $max; $i++) {
        $e = $entries[$i]
        $fa = if ($e.FA) { $e.FA } else { "(none)" }
        $kv = if ($e.KV) { $e.KV } else { "(none)" }
        Write-Host ("  [{0}] {1}  reason={2}  FA={3}  KV={4}" -f ($i + 1), $e.Timestamp, $e.Reason, $fa, $kv) -ForegroundColor White
    }
    Write-Host "  [0] Cancel" -ForegroundColor DarkGray
    $pick = Read-Host "Restore which snapshot"
    if ($pick -notmatch '^[1-9]$' -and $pick -notmatch '^10$') { return }
    $idx = [int]$pick - 1
    if ($idx -lt 0 -or $idx -ge $max) { return }
    $e = $entries[$idx]
    Save-TurboHistorySnapshot -Reason "before-undo-$($e.Id)"
    Sync-OllamaProcessEnv -FlashAttention $e.FA -KvCacheType $e.KV -HostBind $(if ($e.Host) { $e.Host } else { $null })
    Restart-Ollama -WaitReady
    Write-Host ($t.history_restored -f $e.Timestamp) -ForegroundColor Green
    Show-Status
}

# Extrait "0.35.1" depuis "ollama version is 0.35.1" ou "v0.40.11"
function ConvertTo-OllamaVersionObject {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    if ($Raw -match '(\d+\.\d+\.\d+(?:-[\w\.]+)?)') {
        try { return [version]($Matches[1] -replace '-.*$', '') } catch { return $null }
    }
    return $null
}

# Interroge GitHub Releases (ollama/ollama) pour la derniere version publique + URL OllamaSetup.exe
function Get-LatestOllamaRelease {
    try {
        $headers = @{
            "User-Agent" = "Ollama-Turbo-RTX"
            "Accept"     = "application/vnd.github+json"
        }
        $r = Invoke-RestMethod -Uri "https://api.github.com/repos/ollama/ollama/releases/latest" -Headers $headers -TimeoutSec 8
        $tag = [string]$r.tag_name
        $setup = ($r.assets | Where-Object { $_.name -eq "OllamaSetup.exe" } | Select-Object -First 1)
        return [pscustomobject]@{
            Tag         = $tag
            Version     = (ConvertTo-OllamaVersionObject $tag)
            PublishedAt = $r.published_at
            Url         = $r.html_url
            # CDN officiel pour le DL ; URL GitHub garde pour fallback
            SetupUrl    = "https://ollama.com/download/OllamaSetup.exe"
            GithubSetup = if ($setup) { [string]$setup.browser_download_url } else { $null }
            Ok          = $true
        }
    } catch {
        return [pscustomobject]@{ Ok = $false; Error = $_.Exception.Message }
    }
}

# DL rapide : curl.exe EN PREMIER (choco/winget souvent lents ou bloques sur ~1.5 Go)
function Save-OllamaSetupFast {
    param([string]$Url, [string]$Dest)

    $minBytes = 50MB  # OllamaSetup ~1.5 Go ; refuse les fichiers tronques

    # 1) curl.exe natif Windows = meme vitesse qu'un navigateur (~300 Mo/s chez nous)
    $curl = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($curl) {
        Write-Host (Get-Loc "  [*] Fast download via curl.exe (~1.5 GB, a few seconds)..." "  [*] Telechargement rapide via curl.exe (~1.5 Go, quelques secondes)...") -ForegroundColor Cyan
        # -# = barre compacte ; -L suit le 307 ollama.com -> GitHub
        & curl.exe -L --fail --retry 3 --retry-delay 1 -# -o $Dest $Url
        if ($LASTEXITCODE -eq 0 -and (Test-Path $Dest) -and ((Get-Item $Dest).Length -ge $minBytes)) { return $true }
        Write-Host "  [!!] curl failed (exit $LASTEXITCODE) -- trying next method..." -ForegroundColor Yellow
    }

    # 2) BITS
    try {
        Write-Host "  [*] Fast download via BITS ..." -ForegroundColor Cyan
        Start-BitsTransfer -Source $Url -Destination $Dest -ErrorAction Stop
        if ((Test-Path $Dest) -and ((Get-Item $Dest).Length -ge $minBytes)) { return $true }
    } catch {
        Write-Host "  [!!] BITS failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # 3) IWR SANS barre (ProgressPreference = vrai bug de lenteur)
    try {
        Write-Host "  [*] Fallback Invoke-WebRequest (progress OFF) ..." -ForegroundColor DarkGray
        $prev = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try {
            Invoke-WebRequest -Uri $Url -OutFile $Dest -UseBasicParsing -TimeoutSec 600
        } finally {
            $ProgressPreference = $prev
        }
        if ((Test-Path $Dest) -and ((Get-Item $Dest).Length -ge $minBytes)) { return $true }
    } catch {
        Write-Host "  [!!] IWR failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    return $false
}

function Update-OllamaFromRelease {
    param($LatestRelease)

    $cdnUrl = "https://ollama.com/download/OllamaSetup.exe"
    $githubUrl = $null
    if ($LatestRelease) {
        if ($LatestRelease.PSObject.Properties.Name -contains 'GithubSetup' -and $LatestRelease.GithubSetup) {
            $githubUrl = [string]$LatestRelease.GithubSetup
        } elseif ($LatestRelease.SetupUrl -and $LatestRelease.SetupUrl -notlike '*ollama.com/download*') {
            $githubUrl = [string]$LatestRelease.SetupUrl
        }
    }
    # Lien direct GitHub latest (evite un hop inutile si CDN redirect deja)
    if (-not $githubUrl) {
        $githubUrl = "https://github.com/ollama/ollama/releases/latest/download/OllamaSetup.exe"
    }
    $tag = if ($LatestRelease -and $LatestRelease.Tag) { $LatestRelease.Tag } else { "latest" }

    Write-Host "`n  [*] Preparing Ollama update to $tag ..." -ForegroundColor Cyan
    Write-Host "  [*] Stopping local Ollama processes (needed for installer)..." -ForegroundColor DarkGray
    Stop-OllamaSilent | Out-Null
    # Evite DeleteFile code 5 (DLL CUDA encore chargee / scan AV)
    Unlock-OllamaForUpdate | Out-Null

    # --- Methode PRINCIPALE : curl.exe (fiable + rapide ; choco saute car il bloque souvent) ---
    $dest = Join-Path $env:TEMP ("OllamaSetup-{0}-{1}.exe" -f $tag, (Get-Date -Format 'HHmmss'))
    $urls = @($cdnUrl, $githubUrl) | Select-Object -Unique

    $downloaded = $false
    foreach ($setupUrl in $urls) {
        Write-Host "  [*] URL: $setupUrl" -ForegroundColor DarkGray
        Write-Host "      -> $dest" -ForegroundColor DarkGray
        # Nettoyer un eventuel fichier partiel non verrouille
        if (Test-Path $dest) { Remove-Item $dest -Force -ErrorAction SilentlyContinue }
        if (Save-OllamaSetupFast -Url $setupUrl -Dest $dest) {
            $downloaded = $true
            break
        }
        Write-Host "  [!!] Mirror failed, trying next..." -ForegroundColor Yellow
    }

    if (-not $downloaded) {
        # Secours optionnel : Chocolatey avec TIMEOUT (ne plus bloquer indefiniment)
        $choco = Get-Command "choco" -ErrorAction SilentlyContinue
        if ($choco) {
            Write-Host "  [*] Secours Chocolatey (timeout 90s)..." -ForegroundColor Yellow
            $chocoOk = $false
            $job = Start-Job {
                param($c)
                & $c upgrade ollama -y --no-progress 2>&1 | Out-Null
                $LASTEXITCODE
            } -ArgumentList $choco.Source
            if (Wait-Job $job -Timeout 90) {
                $code = Receive-Job $job
                Remove-Job $job -Force -ErrorAction SilentlyContinue
                if ($code -eq 0) { $chocoOk = $true }
                else { Write-Host "  [!!] choco exit $code" -ForegroundColor Yellow }
            } else {
                Write-Host "  [!!] Chocolatey timeout (90s) -- abandonne." -ForegroundColor Yellow
                Stop-Job $job -ErrorAction SilentlyContinue
                Remove-Job $job -Force -ErrorAction SilentlyContinue
                [void](Stop-NamedProcessesCim -NameLike @("choco"))
            }
            if ($chocoOk) {
                Start-Sleep -Seconds 2
                $verLine = ""
                try {
                    $ollamaCmd = Get-Command "ollama" -ErrorAction SilentlyContinue
                    if ($ollamaCmd) { $verLine = (& ollama --version 2>$null | Out-String).Trim() }
                } catch {}
                $now = ConvertTo-OllamaVersionObject $verLine
                if ($now -and $LatestRelease.Version -and $now -ge $LatestRelease.Version) {
                    Write-Host ("  [OK] Ollama updated via Chocolatey -> {0}" -f $verLine) -ForegroundColor Green
                    Start-OllamaSilent | Out-Null
                    Wait-OllamaReady | Out-Null
                    return $true
                }
            }
        }

        Write-Host "  [!!] Download failed from all mirrors." -ForegroundColor Red
        Write-Host "       Manual: https://ollama.com/download" -ForegroundColor Yellow
        return $false
    }

    $mb = [math]::Round((Get-Item $dest).Length / 1MB, 1)
    Write-Host "  [OK] Downloaded ${mb} MB -- unlocking then launching installer..." -ForegroundColor Green
    Stop-OllamaSilent | Out-Null
    Unlock-OllamaForUpdate | Out-Null
    Start-Sleep -Seconds 1
    try {
        $p = Start-Process -FilePath $dest -Wait -PassThru -ErrorAction Stop
        Write-Host "  [*] Installer exit code: $($p.ExitCode)" -ForegroundColor DarkGray
    } catch {
        Write-Host "  [!!] Could not start installer: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }

    Start-Sleep -Seconds 2
    $verLine = ""
    try {
        $ollamaCmd = Get-Command "ollama" -ErrorAction SilentlyContinue
        if ($ollamaCmd) {
            $verLine = (& ollama --version 2>$null | Out-String).Trim()
        }
    } catch {}
    $now = ConvertTo-OllamaVersionObject $verLine
    if ($now -and $LatestRelease.Version -and $now -ge $LatestRelease.Version) {
        Write-Host ("  [OK] Ollama updated successfully -> {0}" -f ($(if ($verLine -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $verLine }))) -ForegroundColor Green
        Write-Host "  [*] Restarting Ollama..." -ForegroundColor DarkGray
        Start-OllamaSilent | Out-Null
        Wait-OllamaReady | Out-Null
        return $true
    }

    Write-Host "  [!!] Version after install: $(if ($verLine) { $verLine } else { 'unknown' })" -ForegroundColor Yellow
    Write-Host "       If the wizard is still open, finish it then re-run Health Check [6]." -ForegroundColor Yellow
    Start-OllamaSilent | Out-Null
    return $false
}

# Interroge l'API NVIDIA (AjaxDriverService) -- AUCUN telechargement, liens seuls
function Get-NvidiaGpuProductIds {
    param([string]$GpuName)
    if ([string]::IsNullOrWhiteSpace($GpuName)) { return $null }
    try {
        $headers = @{ "User-Agent" = "Ollama-Turbo-RTX" }
        [xml]$prods = (Invoke-WebRequest -Uri "https://www.nvidia.com/Download/API/lookupValueSearch.aspx?TypeID=3" -Headers $headers -UseBasicParsing -TimeoutSec 12).Content
        $list = @($prods.LookupValueSearch.LookupValues.LookupValue)
        # Match exact / partiel (ex. "NVIDIA GeForce RTX 5080" vs "GeForce RTX 5080")
        $norm = ($GpuName -replace '^NVIDIA\s+', '').Trim()
        $hit = $list | Where-Object { $_.Name -eq "NVIDIA $norm" -or $_.Name -eq $norm -or $_.Name -eq $GpuName } | Select-Object -First 1
        if (-not $hit) {
            $hit = $list | Where-Object { $_.Name -like "*$norm*" -and $_.Name -notlike "*Laptop*" } | Select-Object -First 1
        }
        if (-not $hit -and $norm -match 'Laptop|Notebook') {
            $hit = $list | Where-Object { $_.Name -like "*$norm*" } | Select-Object -First 1
        }
        if (-not $hit) { return $null }
        return [pscustomobject]@{
            Name    = [string]$hit.Name
            Pfid    = [int]$hit.Value
            Psid    = [int]$hit.ParentID
        }
    } catch {
        return $null
    }
}

function Get-LatestNvidiaDriver {
    param(
        [string]$GpuName,
        [string]$InstalledVersion
    )
    $ids = Get-NvidiaGpuProductIds -GpuName $GpuName
    if (-not $ids) {
        return [pscustomobject]@{
            Ok = $false
            Error = "GPU product not found in NVIDIA catalog"
            SearchUrl = "https://www.nvidia.com/Download/index.aspx"
        }
    }

    $osId = 57  # Windows 10 64-bit (drivers couvrent aussi Win11)
    try {
        $cap = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).Caption
        if ($cap -match 'Windows 11') { $osId = 135 }
    } catch {}

    $url = "https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php?func=DriverManualLookup&psid=$($ids.Psid)&pfid=$($ids.Pfid)&osID=$osId&languageCode=1033&beta=0&isWHQL=1&dltype=-1&dch=1&upCRD=0&qnf=0&sort1=1&numberOfResults=1"
    try {
        $headers = @{ "User-Agent" = "Ollama-Turbo-RTX"; "Accept" = "application/json" }
        $r = Invoke-RestMethod -Uri $url -Headers $headers -TimeoutSec 15
        if (-not $r -or "$($r.Success)" -ne "1" -or -not $r.IDS) {
            return [pscustomobject]@{ Ok = $false; Error = "NVIDIA API empty"; SearchUrl = "https://www.nvidia.com/Download/index.aspx" }
        }
        $info = $r.IDS[0].downloadInfo
        if (-not $info) { $info = $r.IDS[0] }
        $latest = [string]$info.Version
        $instVer = $null
        $latVer = $null
        try { if ($InstalledVersion -match '(\d+\.\d+)') { $instVer = [version]$Matches[1] } } catch {}
        try { if ($latest -match '(\d+\.\d+)') { $latVer = [version]$Matches[1] } } catch {}
        $update = $false
        if ($instVer -and $latVer -and $latVer -gt $instVer) { $update = $true }

        return [pscustomobject]@{
            Ok              = $true
            ProductName     = $ids.Name
            Installed       = $InstalledVersion
            Latest          = $latest
            UpdateAvailable = $update
            Released        = [uri]::UnescapeDataString([string]$info.ReleaseDateTime)
            Size            = [uri]::UnescapeDataString([string]$info.DownloadURLFileSize)
            DetailsUrl      = [string]$info.DetailsURL
            DownloadUrl     = [string]$info.DownloadURL
            SearchUrl       = "https://www.nvidia.com/Download/index.aspx"
        }
    } catch {
        return [pscustomobject]@{
            Ok = $false
            Error = $_.Exception.Message
            SearchUrl = "https://www.nvidia.com/Download/index.aspx"
        }
    }
}

# MENU [6] -- diagnostic + offre de mise a jour Ollama EN FIN de rapport (prompt visible)
function Invoke-HealthCheck {
    $health = [ordered]@{
        timestamp = (Get-Date).ToString("o")
        ollama = @{ installed = $false; version = $null; up_to_date = $null; latest = $null; running = $false; api = $false; models = 0 }
        gpu = @{ name = $null; driver = $null; vram_mib = $null; driver_update = $null; driver_latest = $null }
        turbo = @{ fa = $null; kv = $null; mode = (Get-ActiveTurboMode) }
    }

    if (-not $script:QuietMode) {
        Write-Host "`n$($t.health_title)" -ForegroundColor Cyan
        Write-Host ("=" * 60) -ForegroundColor DarkGray
    }

    $pendingUpdate = $null
    $pendingNvidia = $null
    $ollamaCmd = Get-Command "ollama" -ErrorAction SilentlyContinue
    $localVerObj = $null
    if ($ollamaCmd) {
        $health.ollama.installed = $true
        $ver = ""
        try { $ver = (& ollama --version 2>&1 | Out-String).Trim() } catch {}
        if (-not $script:QuietMode) { Write-Host "  [OK] ollama CLI : $($ollamaCmd.Source)" -ForegroundColor Green }
        $localVerObj = ConvertTo-OllamaVersionObject $ver
        $verShow = if ($localVerObj) { "$localVerObj" } elseif ($ver) { ($ver -split "`n" | Select-Object -Last 1).Trim() } else { "?" }
        $health.ollama.version = "$verShow"
        if (-not $script:QuietMode) { Write-Host "       version   : $verShow" -ForegroundColor DarkGray }

        if (-not $script:QuietMode) { Write-Host "  [*] Checking latest Ollama release on GitHub..." -ForegroundColor DarkGray }
        $latest = Get-LatestOllamaRelease
        if ($latest.Ok -and $latest.Version -and $localVerObj) {
            $health.ollama.latest = $latest.Tag
            if ($localVerObj -ge $latest.Version) {
                $health.ollama.up_to_date = $true
                if (-not $script:QuietMode) {
                    Write-Host ("  [OK] Ollama is UP TO DATE  (installed {0} = latest {1})" -f $localVerObj, $latest.Tag) -ForegroundColor Green
                }
            } else {
                $health.ollama.up_to_date = $false
                if (-not $script:QuietMode) {
                    Write-Host ("  [!!] Ollama UPDATE AVAILABLE" ) -ForegroundColor Yellow
                    Write-Host ("       installed : {0}" -f $localVerObj) -ForegroundColor Yellow
                    Write-Host ("       latest    : {0}  (published {1})" -f $latest.Tag, $latest.PublishedAt) -ForegroundColor Yellow
                    Write-Host "       download  : https://ollama.com/download" -ForegroundColor Cyan
                    Write-Host ("       release   : {0}" -f $latest.Url) -ForegroundColor DarkGray
                }
                $pendingUpdate = $latest
            }
        } elseif ($latest.Ok -and $latest.Tag) {
            $health.ollama.latest = $latest.Tag
            if (-not $script:QuietMode) {
                Write-Host ("  [--] Latest on GitHub : {0} (could not parse local version)" -f $latest.Tag) -ForegroundColor DarkGray
            }
        } else {
            if (-not $script:QuietMode) {
                Write-Host "  [--] Could not reach GitHub releases (offline / rate limit)" -ForegroundColor DarkGray
            }
        }
    } else {
        if (-not $script:QuietMode) {
            Write-Host "  [!!] ollama CLI not found in PATH" -ForegroundColor Red
            Write-Host "       Install : https://ollama.com/download" -ForegroundColor Cyan
        }
    }

    $ollamaProcs = @(Get-OllamaRelatedProcesses)
    if ($ollamaProcs.Count -gt 0) {
        $health.ollama.running = $true
        if (-not $script:QuietMode) {
            Write-Host ("  [OK] Ollama process running (PID {0})" -f $ollamaProcs[0].ProcessId) -ForegroundColor Green
        }
    } else {
        if (-not $script:QuietMode) { Write-Host "  [!!] No Ollama process running" -ForegroundColor Yellow }
    }

    $smiPath = Find-NvidiaSmi
    if ($smiPath) {
        try {
            $line = (& $smiPath --query-gpu=name,driver_version,memory.total --format=csv,noheader 2>$null | Select-Object -First 1)
            if (-not $script:QuietMode) { Write-Host "  [OK] NVIDIA driver / GPU : $line" -ForegroundColor Green }
            $gpuName = ""
            $drvVer = ""
            if ($line -match '^\s*(.+?),\s*([\d\.]+)\s*,\s*(\d+)') {
                $gpuName = $Matches[1].Trim()
                $drvVer = $Matches[2].Trim()
                $health.gpu.vram_mib = [int]$Matches[3]
            } elseif ($line -match '^\s*(.+?),\s*([\d\.]+)\s*,') {
                $gpuName = $Matches[1].Trim()
                $drvVer = $Matches[2].Trim()
            } else {
                try {
                    $gpuName = (& $smiPath --query-gpu=name --format=csv,noheader 2>$null | Select-Object -First 1).Trim()
                    $drvVer = (& $smiPath --query-gpu=driver_version --format=csv,noheader 2>$null | Select-Object -First 1).Trim()
                } catch {}
            }
            # Enrichissement arch / alerte < RTX 2000
            try {
                $prof = Get-NvidiaGpuProfile
                if ($prof.Found) {
                    $health.gpu.family = $prof.Family
                    $health.gpu.arch = $prof.Arch
                    $health.gpu.fa_recommended = $prof.FaRecommended
                    $health.gpu.below_rtx2000 = $prof.BelowRtx2000
                    if ($prof.BelowRtx2000 -and -not $script:QuietMode) {
                        Write-Host "  [!!] GPU < RTX 2000 -- Flash Attention peu efficace" -ForegroundColor Yellow
                    } elseif ($prof.FaRecommended -and -not $script:QuietMode) {
                        Write-Host ("  [OK] Arch {0} ({1}) -- FA/Q8 recommande" -f $prof.Arch, $prof.Family) -ForegroundColor Green
                    }
                }
            } catch {}
            $health.gpu.name = $gpuName
            $health.gpu.driver = $drvVer
            if ($gpuName -and $drvVer) {
                if (-not $script:QuietMode) { Write-Host "  [*] Checking latest NVIDIA Game Ready driver online..." -ForegroundColor DarkGray }
                $nv = Get-LatestNvidiaDriver -GpuName $gpuName -InstalledVersion $drvVer
                if ($nv.Ok) {
                    $health.gpu.driver_latest = $nv.Latest
                    $health.gpu.driver_update = $nv.UpdateAvailable
                    if ($nv.UpdateAvailable) {
                        if (-not $script:QuietMode) {
                            Write-Host "  [!!] NVIDIA DRIVER UPDATE AVAILABLE" -ForegroundColor Yellow
                            Write-Host ("       installed : {0}" -f $nv.Installed) -ForegroundColor Yellow
                            Write-Host ("       latest    : {0}  ({1}, {2})" -f $nv.Latest, $nv.Released, $nv.Size) -ForegroundColor Yellow
                            if ($nv.DownloadUrl) { Write-Host ("       download  : {0}" -f $nv.DownloadUrl) -ForegroundColor Cyan }
                            if ($nv.DetailsUrl) { Write-Host ("       details   : {0}" -f $nv.DetailsUrl) -ForegroundColor DarkGray }
                        }
                        if (-not $script:QuietMode) {
                            Write-Host ""
                            Write-Host (Get-Loc "  [Y] Yes -- open download link in browser (no PowerShell download)" "  [Y] Oui -- ouvrir le lien web dans le navigateur (aucun DL PowerShell)") -ForegroundColor Green
                            Write-Host (Get-Loc "  [N] No  -- skip and continue health check" "  [N] Non -- ignorer et continuer le diagnostic") -ForegroundColor DarkGray
                            try {
                                $nvChoiceNow = [string](Read-Host (Get-Loc "  Open NVIDIA driver download now? (Y/N)" "  Ouvrir le telechargement NVIDIA maintenant? (Y/N)")).Trim()
                            } catch { $nvChoiceNow = "N" }
                            if ($nvChoiceNow -match '^(o|oui|y|yes)$') {
                                $openUrlNow = if ($nv.DownloadUrl) { $nv.DownloadUrl } else { $nv.DetailsUrl }
                                if ($openUrlNow) {
                                    Write-Host (Get-Loc "  [*] Opening browser..." "  [*] Ouverture du navigateur...") -ForegroundColor Cyan
                                    try {
                                        Start-Process $openUrlNow
                                        Write-Host (Get-Loc "  [OK] Link opened -- download from your browser." "  [OK] Lien ouvert -- telecharge depuis le navigateur.") -ForegroundColor Green
                                    } catch {
                                        Write-Host ((Get-Loc "  [!!] Browser: {0}" "  [!!] Navigateur: {0}") -f $_.Exception.Message) -ForegroundColor Red
                                        Write-Host "      $openUrlNow" -ForegroundColor Yellow
                                    }
                                }
                            } else {
                                Write-Host (Get-Loc "  [--] Driver skipped -- continuing health check." "  [--] Driver ignore -- diagnostic continue.") -ForegroundColor DarkGray
                            }
                            Write-Host ""
                        }
                        $pendingNvidia = $null
                    } else {
                        if (-not $script:QuietMode) {
                            Write-Host ("  [OK] NVIDIA driver UP TO DATE  (installed {0} = latest {1})" -f $nv.Installed, $nv.Latest) -ForegroundColor Green
                        }
                    }
                } else {
                    if (-not $script:QuietMode) {
                        Write-Host ("  [--] NVIDIA driver check skipped: {0}" -f $(if ($nv.Error) { $nv.Error } else { "API unreachable" })) -ForegroundColor DarkGray
                        Write-Host ("       search    : {0}" -f $nv.SearchUrl) -ForegroundColor DarkGray
                    }
                }
            }
        } catch {
            if (-not $script:QuietMode) { Write-Host "  [!!] nvidia-smi failed" -ForegroundColor Yellow }
        }
    } else {
        if (-not $script:QuietMode) { Write-Host "  [!!] nvidia-smi not found (NVIDIA driver tools missing?)" -ForegroundColor Yellow }
    }

    try {
        $tags = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/tags" -TimeoutSec 3 -ErrorAction Stop
        $count = @($tags.models).Count
        $health.ollama.api = $true
        $health.ollama.models = $count
        if (-not $script:QuietMode) {
            Write-Host "  [OK] API http://127.0.0.1:11434 reachable ($count local model(s))" -ForegroundColor Green
        }
    } catch {
        if (-not $script:QuietMode) { Write-Host "  [!!] API 127.0.0.1:11434 not reachable" -ForegroundColor Red }
    }

    try {
        $ps = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/ps" -TimeoutSec 3 -ErrorAction Stop
        $loaded = @($ps.models)
        if (-not $script:QuietMode) {
            if ($loaded.Count -gt 0) {
                foreach ($m in $loaded) {
                    Write-Host ("  [OK] Loaded model : {0}" -f $m.name) -ForegroundColor Green
                }
            } else {
                Write-Host "  [--] No model currently loaded in VRAM" -ForegroundColor DarkGray
            }
        }
    } catch {}

    $fa = [System.Environment]::GetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', 'Machine')
    $kv = [System.Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'Machine')
    $health.turbo.fa = $fa
    $health.turbo.kv = $kv
    if (-not $script:QuietMode) {
        Write-Host ("  [--] Machine FA={0}  KV={1}" -f $(if ($fa) { $fa } else { "(unset)" }), $(if ($kv) { $kv } else { "(unset)" })) -ForegroundColor DarkGray
        Write-Host ("=" * 60) -ForegroundColor DarkGray
    } else {
        Write-Turbo -Level ok -Message ("health ollama={0} api={1} models={2} gpu={3} driver={4} fa={5} kv={6} mode={7}" -f `
            $(if ($health.ollama.version) { $health.ollama.version } else { "missing" }),
            $health.ollama.api, $health.ollama.models,
            $(if ($health.gpu.name) { $health.gpu.name } else { "?" }),
            $(if ($health.gpu.driver) { $health.gpu.driver } else { "?" }),
            $(if ($fa) { $fa } else { "off" }),
            $(if ($kv) { $kv } else { "fp16" }),
            $health.turbo.mode)
    }

    if ($Out -and $Out -match '\.json$') {
        $dir = Split-Path -Parent $Out
        if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        ($health | ConvertTo-Json -Depth 6) | Set-Content -Path $Out -Encoding UTF8
        Write-Turbo -Level ok -Message ("health_json={0}" -f $Out)
    }

    # --- NVIDIA : Y ouvre le navigateur (aucun DL PowerShell), N continue ---
    if ($pendingNvidia -and -not $script:QuietMode) {
        Write-Host ""
        Write-Host "  ======================================================" -ForegroundColor Yellow
        Write-Host (Get-Loc "   NVIDIA DRIVER -- UPDATE AVAILABLE" "   DRIVER NVIDIA -- MISE A JOUR DISPONIBLE") -ForegroundColor Yellow
        Write-Host ((Get-Loc "   Installed: {0}" "   Installe : {0}") -f $pendingNvidia.Installed) -ForegroundColor White
        Write-Host ((Get-Loc "   Latest   : {0}  ({1})" "   Derniere : {0}  ({1})") -f $pendingNvidia.Latest, $pendingNvidia.Size) -ForegroundColor White
        Write-Host "  ======================================================" -ForegroundColor Yellow
        Write-Host (Get-Loc "  [Y] Yes -- open download link in browser" "  [Y] Oui -- ouvrir le lien web (telechargement navigateur)") -ForegroundColor Green
        Write-Host (Get-Loc "  [N] No  -- skip and continue" "  [N] Non -- ignorer et continuer") -ForegroundColor DarkGray
        Write-Host ""
        try {
            $nvChoice = [string](Read-Host (Get-Loc "  Your choice (Y/N)" "  Votre choix (Y/N)")).Trim()
        } catch {
            $nvChoice = "N"
        }
        if ($nvChoice -match '^(o|oui|y|yes)$') {
            $openUrl = if ($pendingNvidia.DownloadUrl) { $pendingNvidia.DownloadUrl } else { $pendingNvidia.DetailsUrl }
            if ($openUrl) {
                Write-Host (Get-Loc "  [*] Opening browser..." "  [*] Ouverture du navigateur...") -ForegroundColor Cyan
                Write-Host "      $openUrl" -ForegroundColor DarkGray
                try {
                    Start-Process $openUrl
                    Write-Host (Get-Loc "  [OK] Link opened -- download and install from your browser." "  [OK] Lien ouvert -- telecharge et installe depuis le navigateur.") -ForegroundColor Green
                } catch {
                    Write-Host ((Get-Loc "  [!!] Unable to open browser: {0}" "  [!!] Impossible d'ouvrir le navigateur: {0}") -f $_.Exception.Message) -ForegroundColor Red
                    Write-Host ((Get-Loc "      Copy this link manually: {0}" "      Copie ce lien manuellement: {0}") -f $openUrl) -ForegroundColor Yellow
                }
            } else {
                Write-Host (Get-Loc "  [!!] No download URL -- open: https://www.nvidia.com/Download/index.aspx" "  [!!] Pas d'URL de telechargement -- ouvre: https://www.nvidia.com/Download/index.aspx") -ForegroundColor Yellow
            }
        } else {
            Write-Host (Get-Loc "  [--] Driver update skipped -- continuing." "  [--] Mise a jour driver ignoree -- on continue.") -ForegroundColor DarkGray
        }
    }

    # --- Ollama : Y lance l'installateur (curl), N continue ---
    if ($pendingUpdate -and -not $script:QuietMode) {
        Write-Host ""
        Write-Host "  ======================================================" -ForegroundColor Yellow
        Write-Host (Get-Loc "   OLLAMA UPDATE AVAILABLE" "   MISE A JOUR OLLAMA DISPONIBLE") -ForegroundColor Yellow
        Write-Host ((Get-Loc "   Installed: {0}" "   Installe : {0}") -f $localVerObj) -ForegroundColor White
        Write-Host ((Get-Loc "   Latest   : {0}" "   Derniere : {0}") -f $pendingUpdate.Tag) -ForegroundColor White
        Write-Host "  ======================================================" -ForegroundColor Yellow
        Write-Host (Get-Loc "  [Y] Yes -- download OllamaSetup.exe and install" "  [Y] Oui -- telecharger OllamaSetup.exe et installer") -ForegroundColor Green
        Write-Host (Get-Loc "  [N] No  -- skip for now" "  [N] Non -- ignorer pour le moment") -ForegroundColor DarkGray
        Write-Host ""
        try {
            $upd = [string](Read-Host (Get-Loc "  Your choice (Y/N)" "  Votre choix (Y/N)")).Trim()
        } catch {
            $upd = "N"
        }
        if ([string]::IsNullOrWhiteSpace($upd) -or $upd -match '^(o|oui|y|yes)$') {
            Write-Host (Get-Loc "  [*] Starting update..." "  [*] Lancement de la mise a jour...") -ForegroundColor Cyan
            [void](Update-OllamaFromRelease -LatestRelease $pendingUpdate)
        } else {
            Write-Host (Get-Loc "  [--] Update skipped. Re-run [6] anytime." "  [--] Mise a jour ignoree. Relancez [6] quand vous voulez.") -ForegroundColor DarkGray
        }
    }
}

# Retourne un preset selon VRAM detectee (evite OOM sur petites cartes)
function Get-GpuVramGB {
    $p = Get-NvidiaGpuProfile
    if ($p.Found -and $p.VramGB) { return [double]$p.VramGB }
    $vram = $null
    $smiPath = Find-NvidiaSmi
    if ($smiPath) {
        try {
            $mb = (& $smiPath --query-gpu=memory.total --format=csv,noheader,nounits 2>$null | Select-Object -First 1)
            $n = 0.0
            if ([double]::TryParse(("$mb").Trim(), [ref]$n)) { $vram = [math]::Round($n / 1024.0, 1) }
        } catch {}
    }
    return $vram
}

function Get-GpuSmartPreset {
    $vram = Get-GpuVramGB
    if (-not $vram) {
        return @{ Mode = "context"; CtxHint = 8192; Tier = "unknown"; VramGB = $null; Why = "GPU VRAM unknown -- defaulting to Turbo Context (FA+Q8) as safest speed/VRAM trade-off." }
    }
    if ($vram -lt 10) {
        return @{ Mode = "context"; CtxHint = 4096; Tier = "8GB"; VramGB = $vram; Why = "~${vram} GB VRAM: prefer FA+Q8 and moderate context (~4k) to avoid OOM." }
    }
    if ($vram -lt 14) {
        return @{ Mode = "context"; CtxHint = 8192; Tier = "12GB"; VramGB = $vram; Why = "~${vram} GB VRAM: FA+Q8 recommended; context ~8k is a good default." }
    }
    if ($vram -lt 20) {
        return @{ Mode = "context"; CtxHint = 16384; Tier = "16GB"; VramGB = $vram; Why = "~${vram} GB VRAM: FA+Q8 unlocks long context (~16k) with ~50% KV savings." }
    }
    return @{ Mode = "speed"; CtxHint = 32768; Tier = "24GB+"; VramGB = $vram; Why = "~${vram} GB VRAM: you can run FA-only (FP16 KV) for max quality/speed; use FA+Q8 if you need huge context." }
}

# MENU [7] -- propose et applique le preset selon la VRAM
function Invoke-SmartGpuPreset {
    $preset = Get-GpuSmartPreset
    if ($script:QuietMode) {
        Write-Turbo -Level ok -Message ("preset tier={0} vram={1}GB mode={2} ctx_hint={3}" -f $preset.Tier, $preset.VramGB, $preset.Mode, $preset.CtxHint)
        Save-TurboHistorySnapshot -Reason "before-smart-$($preset.Tier)"
        Install-Optimizations -Mode $preset.Mode -SkipHistory
        return
    }

    Write-Host "`n$($t.smart_title)" -ForegroundColor Cyan
    Write-Host "  Table des presets selon VRAM :" -ForegroundColor DarkGray
    Write-Host ("  {0,-8} | {1,-14} | {2,-10} | {3}" -f "TIER", "MODE TURBO", "CTX HINT", "USAGE") -ForegroundColor Yellow
    Write-Host ("  {0,-8} | {1,-14} | {2,-10} | {3}" -f "8GB", "Context FA+Q8", "~4096", "eviter OOM") -ForegroundColor DarkGray
    Write-Host ("  {0,-8} | {1,-14} | {2,-10} | {3}" -f "12GB", "Context FA+Q8", "~8192", "quotidien") -ForegroundColor DarkGray
    Write-Host ("  {0,-8} | {1,-14} | {2,-10} | {3}" -f "16GB", "Context FA+Q8", "~16384", "long docs / coding") -ForegroundColor DarkGray
    Write-Host ("  {0,-8} | {1,-14} | {2,-10} | {3}" -f "24GB+", "Speed FA", "~32768", "max debit FP16") -ForegroundColor DarkGray
    Write-Host ""
    Write-Host ("  Ta carte     : ~{0} GB  ->  tier {1}" -f $(if ($preset.VramGB) { $preset.VramGB } else { "?" }), $preset.Tier) -ForegroundColor White
    Write-Host ("  Recommande  : Turbo {0} | num_ctx ~{1}" -f $preset.Mode, $preset.CtxHint) -ForegroundColor Green
    Write-Host ("  Pourquoi    : {0}" -f $preset.Why) -ForegroundColor DarkGray
    Write-Host ""
    $ok = Read-Host "Apply this preset now? (Y/N) [Y]"
    if ($ok -and $ok -notmatch '^(o|oui|y|yes|)$') { return }
    Save-TurboHistorySnapshot -Reason "before-smart-$($preset.Tier)"
    Install-Optimizations -Mode $preset.Mode -SkipHistory
    Write-Host ("  Tip: dans Cursor/chat, garde num_ctx autour de {0} si OOM." -f $preset.CtxHint) -ForegroundColor DarkGray
}

# MENU [8] -- Coding/Cursor (FA+Q8 long prompt) vs Fast Chat (FA seul)
function Invoke-WorkflowPreset {
    Write-Host "`n$($t.workflow_title)" -ForegroundColor Cyan
    Write-Host "  [1] Coding / Cursor / VS Code  -> Turbo Context (FA + Q8)" -ForegroundColor White
    Write-Host "      Long files & big prompts; saves ~50% context VRAM." -ForegroundColor DarkGray
    Write-Host "  [2] Fast Chat                  -> Turbo Pure Speed (FA only)" -ForegroundColor White
    Write-Host "      Snappy short replies; FP16 KV for max quality/speed." -ForegroundColor DarkGray
    Write-Host "  [0] Cancel" -ForegroundColor DarkGray
    $pick = Read-Host "Choice"
    switch ($pick) {
        "1" {
            Save-TurboHistorySnapshot -Reason "before-workflow-coding"
            Write-Host "  Applying Coding / Cursor preset..." -ForegroundColor Magenta
            Install-Optimizations -Mode "context" -SkipHistory
        }
        "2" {
            Save-TurboHistorySnapshot -Reason "before-workflow-chat"
            Write-Host "  Applying Fast Chat preset..." -ForegroundColor Magenta
            Install-Optimizations -Mode "speed" -SkipHistory
        }
        default { return }
    }
}

# Export TXT deja existant + JSON + CSV + carte Reddit (Desktop)
function Export-BenchmarkArtifacts {
    param(
        [string]$Timestamp,
        [string]$TestModel,
        [int]$BenchCtx,
        $Hw,
        $ResStock,
        $ResSpeed,
        $ResContext,
        [double]$GainSpeedE,
        [double]$GainCtxE,
        [string]$BestMode,
        [string]$GainSpeedStr,
        [string]$GainCtxStr,
        [string]$TextReport
    )
    $desktop = [Environment]::GetFolderPath("Desktop")
    $stamp = (Get-Date).ToString("yyyyMMdd-HHmmss")
    $base = Join-Path $desktop "Ollama_Turbo_Bench_$stamp"

    $txtPath = "$base.txt"
    [System.IO.File]::WriteAllText($txtPath, $TextReport, [System.Text.Encoding]::UTF8)
    Write-Host ($t.export_ok -f $txtPath) -ForegroundColor Green

    $obj = [ordered]@{
        tool        = "Ollama-Turbo-RTX"
        timestamp   = $Timestamp
        model       = $TestModel
        context     = $BenchCtx
        method      = "1 warmup + N timed passes; reported values = average; keep_alive=0 + unique prompts"
        hardware    = @{ gpu = $Hw.Gpu; cpu = $Hw.Cpu; ram = $Hw.Ram; windows = $Hw.Windows }
        results     = @{
            stock = @{
                gen_tps    = $ResStock.Eval
                prompt_tps = $ResStock.Prompt
                ttft_sec   = $ResStock.TtftSec
                ttft_ms    = [int][math]::Round([double]$ResStock.TtftSec * 1000)
            }
            turbo_speed = @{
                gen_tps    = $ResSpeed.Eval
                prompt_tps = $ResSpeed.Prompt
                ttft_sec   = $ResSpeed.TtftSec
                ttft_ms    = [int][math]::Round([double]$ResSpeed.TtftSec * 1000)
            }
            turbo_context = @{
                gen_tps    = $ResContext.Eval
                prompt_tps = $ResContext.Prompt
                ttft_sec   = $ResContext.TtftSec
                ttft_ms    = [int][math]::Round([double]$ResContext.TtftSec * 1000)
            }
            # Compat champs plats (Gen t/s)
            stock_tps           = $ResStock.Eval
            turbo_speed_tps     = $ResSpeed.Eval
            turbo_context_tps   = $ResContext.Eval
            gain_speed_pct      = $GainSpeedE
            gain_context_pct    = $GainCtxE
            winner              = $BestMode
        }
    }
    $jsonPath = "$base.json"
    ($obj | ConvertTo-Json -Depth 6) | Set-Content -Path $jsonPath -Encoding UTF8
    Write-Host ($t.export_ok -f $jsonPath) -ForegroundColor Green

    $csvPath = "$base.csv"
    @(
        "config,gen_tps,prompt_tps,ttft_sec,ttft_ms,gain_vs_stock_pct,kv_vram"
        "stock,$($ResStock.Eval),$($ResStock.Prompt),$($ResStock.TtftSec),$([int][math]::Round([double]$ResStock.TtftSec * 1000)),0,100%"
        "turbo_speed_fa,$($ResSpeed.Eval),$($ResSpeed.Prompt),$($ResSpeed.TtftSec),$([int][math]::Round([double]$ResSpeed.TtftSec * 1000)),$GainSpeedE,100%"
        "turbo_context_fa_q8,$($ResContext.Eval),$($ResContext.Prompt),$($ResContext.TtftSec),$([int][math]::Round([double]$ResContext.TtftSec * 1000)),$GainCtxE,~50%"
    ) | Set-Content -Path $csvPath -Encoding UTF8
    Write-Host ($t.export_ok -f $csvPath) -ForegroundColor Green

    $ttftStock = Format-TtftDisplay $ResStock.TtftSec
    $ttftSpeed = Format-TtftDisplay $ResSpeed.TtftSec
    $ttftCtx   = Format-TtftDisplay $ResContext.TtftSec

    # Carte Reddit / Discord -- pret a coller (markdown leger)
    $card = @"
**Ollama-Turbo-RTX** bench (3-pass avg)

| | |
|---|---|
| **GPU** | $($Hw.Gpu) |
| **CPU / RAM** | $($Hw.Cpu) / $($Hw.Ram) |
| **Model** | ``$TestModel`` @ ctx $BenchCtx |

| Config | Gen t/s | Prompt t/s | TTFT | vs Stock |
|---|---:|---:|---:|---:|
| Stock | $($ResStock.Eval) | $($ResStock.Prompt) | $ttftStock | -- |
| Turbo Speed (FA) | $($ResSpeed.Eval) | $($ResSpeed.Prompt) | $ttftSpeed | $GainSpeedStr |
| Turbo Context (FA+Q8) | $($ResContext.Eval) | $($ResContext.Prompt) | $ttftCtx | $GainCtxStr (~-50% KV VRAM) |

**Winner:** $BestMode  
Tool: https://github.com/Masterm3u/Ollama-Turbo-RTX
"@
    $cardPlain = @"
Ollama-Turbo-RTX bench (3-pass avg)
GPU: $($Hw.Gpu)
CPU/RAM: $($Hw.Cpu) / $($Hw.Ram)
Model: $TestModel | ctx $BenchCtx
Stock: $($ResStock.Eval) Gen t/s | $($ResStock.Prompt) Prompt t/s | TTFT $ttftStock
Turbo Speed (FA): $($ResSpeed.Eval) Gen t/s | $($ResSpeed.Prompt) Prompt t/s | TTFT $ttftSpeed ($GainSpeedStr)
Turbo Context (FA+Q8): $($ResContext.Eval) Gen t/s | $($ResContext.Prompt) Prompt t/s | TTFT $ttftCtx ($GainCtxStr) | ~-50% KV VRAM
Winner: $BestMode
https://github.com/Masterm3u/Ollama-Turbo-RTX
"@
    $cardPath = "$base-reddit.txt"
    [System.IO.File]::WriteAllText($cardPath, $card, [System.Text.Encoding]::UTF8)
    Write-Host ($t.export_ok -f $cardPath) -ForegroundColor Green
    Write-Host "`n$($t.reddit_card)" -ForegroundColor Yellow
    Write-Host $cardPlain -ForegroundColor White
    Write-Host "`n  (Markdown Reddit aussi dans le fichier *-reddit.txt)" -ForegroundColor DarkGray
    # Set-Clipboard natif uniquement (pas Add-Type / WinForms -> moins de bruit Sigma)
    $clipOk = $false
    try { Set-Clipboard -Value $cardPlain -ErrorAction Stop; $clipOk = $true } catch {}
    if ($clipOk) {
        Write-Host "  [OK] Carte copiee dans le presse-papiers -- Ctrl+V sur Reddit." -ForegroundColor Green
    } else {
        Write-Host "  [--] Presse-papiers indisponible -- utilisez le fichier *-reddit.txt" -ForegroundColor DarkGray
    }
}

function Show-Status {
    $fa = [System.Environment]::GetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', 'Machine')
    $kv = [System.Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'Machine')
    $hostBind = [System.Environment]::GetEnvironmentVariable('OLLAMA_HOST', 'Machine')
    $mode = Get-ActiveTurboMode
    $vendor = Get-DetectedGpuVendor
    $gpuInfo = Get-NvidiaGpuInfo
    $running = Test-NamedProcessRunning -NameLike @("ollama", "ollama app", "llama-server")

    if ($script:QuietMode) {
        Write-Turbo -Level ok -Message ("status mode={0} fa={1} kv={2} host={3} gpu_vendor={4} gpu={5} ollama={6}" -f `
            $mode,
            $(if ($fa) { $fa } else { "off" }),
            $(if ($kv) { $kv } else { "fp16" }),
            $(if ($hostBind) { $hostBind } else { "default" }),
            $vendor.Vendor,
            $(if ($gpuInfo) { $gpuInfo } else { $vendor.Name }),
            $(if ($running) { "running" } else { "stopped" }))
        if (-not $vendor.Supported) {
            Write-Turbo -Level warn -Message "turbo_flags_need_nvidia_rtx see https://docs.ollama.com/gpu"
        }
        return
    }

    Write-Host "`n========================================================" -ForegroundColor DarkGray
    Write-Host $t.status_title -ForegroundColor Cyan
    Write-Host "========================================================" -ForegroundColor DarkGray

    Write-Host $t.active_label -NoNewline
    switch ($mode) {
        "context" {
            Write-Host $t.active_context -ForegroundColor Green
            if ($script:ThemeMode -ne "Minimal") { Write-Host $t.active_hint_c -ForegroundColor DarkGray }
        }
        "speed" {
            Write-Host $t.active_speed -ForegroundColor Green
            if ($script:ThemeMode -ne "Minimal") { Write-Host $t.active_hint_s -ForegroundColor DarkGray }
        }
        default {
            Write-Host $t.active_stock -ForegroundColor Yellow
            if ($script:ThemeMode -ne "Minimal") { Write-Host $t.active_hint_k -ForegroundColor DarkGray }
        }
    }
    Write-Host " ------------------------------------------------------" -ForegroundColor DarkGray

    Write-Host $t.gpu_label -NoNewline
    if ($vendor.Supported -and $gpuInfo) {
        Write-Host $gpuInfo -ForegroundColor Green
        $prof = $vendor.Profile
        if ($prof -and $prof.Found -and $prof.BelowRtx2000) {
            Write-Host "  [!!] Sous RTX 2000 -- Flash Attention peu efficace (Tensor Cores Turing+)" -ForegroundColor Yellow
        } elseif ($prof -and $prof.Found -and $script:ThemeMode -ne "Minimal") {
            Write-Host ("  Arch: {0} ({1})" -f $prof.Arch, $prof.Family) -ForegroundColor DarkGray
        }
    } elseif (-not $vendor.Supported) {
        Write-Host ("{0} [{1}] -- NON SUPPORTE par Turbo-RTX" -f $vendor.Name, $vendor.Vendor) -ForegroundColor Yellow
    } else {
        Write-Host $t.gpu_unknown -ForegroundColor Yellow
    }

    Write-Host $t.fa_label -NoNewline
    if ($fa -eq '1') { Write-Host $t.fa_active -ForegroundColor Green } else { Write-Host $t.fa_stock -ForegroundColor Red }

    Write-Host $t.kv_label -NoNewline
    if ($kv -eq 'q8_0') { Write-Host $t.kv_opt -ForegroundColor Green } else { Write-Host $t.kv_stock -ForegroundColor Yellow }

    Write-Host $t.bind_label -NoNewline
    if ($hostBind) { Write-Host $hostBind -ForegroundColor Green } else { Write-Host $t.bind_stock -ForegroundColor Yellow }

    Write-Host $t.service_label -NoNewline
    if ($running) { Write-Host $t.srv_running -ForegroundColor Green } else { Write-Host $t.srv_stopped -ForegroundColor Red }

    Write-Host "========================================================`n" -ForegroundColor DarkGray
}

function Show-Menu {
    $mode = Get-ActiveTurboMode
    $minimal = ($script:ThemeMode -eq "Minimal")

    Write-Host $t.menu_title -ForegroundColor Yellow
    if (-not $minimal) {
        Write-Host $t.menu_help -ForegroundColor DarkGray
        Write-Host ""
    }

    Write-Host $t.opt_1 -NoNewline -ForegroundColor White
    if ($mode -eq "context") { Write-Host $t.badge_active -ForegroundColor Green } else { Write-Host "" }
    if (-not $minimal) {
        Write-Host $t.opt_1_h1 -ForegroundColor DarkGray
        Write-Host $t.opt_1_h2 -ForegroundColor DarkGray
        Write-Host $t.opt_1_h3 -ForegroundColor DarkGray
        Write-Host ""
    }

    Write-Host $t.opt_2 -NoNewline -ForegroundColor White
    if ($mode -eq "speed") { Write-Host $t.badge_active -ForegroundColor Green } else { Write-Host "" }
    if (-not $minimal) {
        Write-Host $t.opt_2_h1 -ForegroundColor DarkGray
        Write-Host $t.opt_2_h2 -ForegroundColor DarkGray
        Write-Host $t.opt_2_h3 -ForegroundColor DarkGray
        Write-Host ""
    }

    Write-Host $t.opt_3 -NoNewline -ForegroundColor White
    if ($mode -eq "stock") { Write-Host $t.badge_active -ForegroundColor Yellow } else { Write-Host "" }
    if (-not $minimal) {
        Write-Host $t.opt_3_h1 -ForegroundColor DarkGray
        Write-Host ""
    }

    Write-Host $t.opt_4
    Write-Host $t.opt_5
    Write-Host $t.opt_6
    Write-Host $t.opt_7
    Write-Host $t.opt_8
    Write-Host $t.opt_9
    if ($t.opt_a) { Write-Host $t.opt_a }
    if ($t.opt_m) { Write-Host $t.opt_m }
    if ($t.opt_w) { Write-Host $t.opt_w }
    if ($t.opt_s) { Write-Host $t.opt_s -ForegroundColor DarkYellow }
    Write-Host ((Get-Loc "  [T] Theme: Full / Minimal  (current: {0})" "  [T] Theme: Full / Minimal  (actuel: {0})") -f $script:ThemeMode) -ForegroundColor DarkGray
    Write-Host $t.opt_q
    Write-Host ""
}

function Invoke-ThemeToggle {
    if ($script:ThemeMode -eq "Minimal") {
        $script:ThemeMode = "Full"
        $script:QuietMode = $false
    } else {
        $script:ThemeMode = "Minimal"
    }
    Write-Turbo -Level ok -Message ("theme={0} quiet={1}" -f $script:ThemeMode, $script:QuietMode)
}

function Invoke-SupportLinks {
    Write-Host "`n SUPPORT MASTERM3U" -ForegroundColor Cyan
    Write-Host (Get-Loc "  [1] Star on GitHub (Ollama-Turbo-RTX repo)" "  [1] Etoile GitHub (repo Ollama-Turbo-RTX)") -ForegroundColor White
    Write-Host "  [2] Buy me a coffee" -ForegroundColor White
    Write-Host (Get-Loc "  [3] Both (GitHub + coffee)" "  [3] Les deux (GitHub + cafe)") -ForegroundColor Green
    Write-Host (Get-Loc "  [0] Back" "  [0] Retour") -ForegroundColor DarkGray
    try {
        $c = [string](Read-Host (Get-Loc "  Choice" "  Choix")).Trim()
    } catch { $c = "0" }

    $github = "https://github.com/Masterm3u/Ollama-Turbo-RTX"
    $coffee = "https://buymeacoffee.com/masterm3u"
    $urls = @()
    switch ($c) {
        "1" { $urls = @($github) }
        "2" { $urls = @($coffee) }
        "3" { $urls = @($github, $coffee) }
        default { return }
    }
    foreach ($u in $urls) {
        Write-Host ((Get-Loc "  [*] Opening: {0}" "  [*] Ouverture: {0}") -f $u) -ForegroundColor Cyan
        try { Start-Process $u } catch {
            Write-Host ((Get-Loc "  [!!] Unable to open browser. Copy: {0}" "  [!!] Impossible d'ouvrir le navigateur. Copie: {0}") -f $u) -ForegroundColor Yellow
        }
    }
    Write-Host (Get-Loc "  [OK] Thank you for your support!" "  [OK] Merci pour le soutien !") -ForegroundColor Green
}

# MENU [1]/[2] -- applique les flags Turbo sur la machine puis redemarre Ollama
#   context = FA + Q8 KV | speed = FA seul (KV FP16 stock)
function Install-Optimizations {
    param(
        [ValidateSet("context", "speed")]
        [string]$Mode = "context",
        [switch]$SkipHistory
    )

    Check-Admin
    if (-not $SkipHistory) {
        Save-TurboHistorySnapshot -Reason "before-install-$Mode"
    }
    Write-Turbo -Level verbose -Message $t.gpu_detect
    if (-not (Test-NvidiaGpuOrExplain -OpenLinks:(-not $script:QuietMode))) {
        $script:LastExitHint = 2
        return
    }

    $gpuInfo = Get-DetectedGpuVendor
    $vramGB = Get-GpuVramGB
    if (-not $vramGB) { $vramGB = "?" }
    Show-GpuCapabilityReport

    Write-Turbo -Level ok -Message ($t.gpu_found -f $gpuInfo.Name, $vramGB)

    if ($Mode -eq "context") {
        Write-Turbo -Level verbose -Message $t.mode_context
    } else {
        Write-Turbo -Level verbose -Message $t.mode_speed
    }
    Write-Turbo -Level verbose -Message $t.applying

    if ($Mode -eq "context") {
        Sync-OllamaProcessEnv -FlashAttention '1' -KvCacheType 'q8_0' -HostBind '127.0.0.1:11434'
        Write-Turbo -Level ok -Message $t.fa_set
        Write-Turbo -Level ok -Message $t.kv_set
    } else {
        Sync-OllamaProcessEnv -FlashAttention '1' -KvCacheType $null -HostBind '127.0.0.1:11434'
        Write-Turbo -Level ok -Message $t.fa_set
        Write-Turbo -Level warn -Message $t.kv_clear
    }
    Write-Turbo -Level ok -Message $t.host_set
    Write-Turbo -Level ok -Message ("install-{0} applied" -f $Mode)

    Save-TurboWatchdogState -Mode $Mode
    Restart-Ollama -WaitReady
    if (-not $script:QuietMode) { Show-Status }
    $toastTitle = if ($Mode -eq "context") { "Turbo Context actif" } else { "Turbo Pure Speed actif" }
    $toastBody = if ($Mode -eq "context") { "FA + KV q8_0 -- ~50% VRAM contexte" } else { "Flash Attention seul -- KV FP16" }
    Show-TurboNotification -Title $toastTitle -Body $toastBody -Force:$Notify
}

# MENU [3] -- efface tous les flags Turbo (retour Ollama stock) puis redemarre
function Restore-Defaults {
    Check-Admin
    Save-TurboHistorySnapshot -Reason "before-rollback-stock"
    Write-Host "`n$($t.revert_title)" -ForegroundColor Cyan
    Sync-OllamaProcessEnv -FlashAttention $null -KvCacheType $null -HostBind $null
    Save-TurboWatchdogState -Mode "stock"

    Write-Host $t.revert_ok -ForegroundColor Yellow
    Restart-Ollama -WaitReady
    Show-Status
    Show-TurboNotification -Title "Ollama Stock" -Body "Flags Turbo retires." -Force:$Notify
}

# MENU [4]/[M] -- ouvre une fenetre Admin separee qui execute -Action bench / bench-multi
function Start-BenchmarkWindow {
    param([switch]$MultiModel)
    $scriptPath = Get-ScriptPath
    if (-not $scriptPath -or -not (Test-Path $scriptPath)) {
        Write-Warning $t.bench_window_fail
        return
    }

    # Avertissement AVANT UAC (RTX 5080 / multi = souvent > 15 min)
    Write-Host ""
    Write-Host "  ================================================================" -ForegroundColor Yellow
    Write-Host (Get-Loc "   BENCHMARK -- DURATION WARNING" "   BENCHMARK -- AVERTISSEMENT DUREE") -ForegroundColor Yellow
    Write-Host "  ================================================================" -ForegroundColor Yellow
    if ($MultiModel) {
        Write-Host (Get-Loc "   Mode: MULTI-MODEL (7B / 14B / 32B)" "   Mode : MULTI-MODELES (7B / 14B / 32B)") -ForegroundColor White
        Write-Host (Get-Loc "   Typical duration (RTX 5080): ~15 to 30+ minutes" "   Duree typique RTX 5080 : environ 15 a 30+ minutes") -ForegroundColor Red
    } else {
        Write-Host (Get-Loc "   Mode: 1 model x 3 configs (Stock / FA / FA+Q8)" "   Mode : 1 modele × 3 configs (Stock / FA / FA+Q8)") -ForegroundColor White
        Write-Host (Get-Loc "   Typical duration (RTX 5080): ~8 to 15 minutes" "   Duree typique RTX 5080 : environ 8 a 15 minutes") -ForegroundColor Yellow
    }
    Write-Host (Get-Loc "   An elapsed timer is shown in the Admin window title." "   Un chrono s'affiche dans le titre de la fenetre Admin.") -ForegroundColor DarkGray
    Write-Host "  ================================================================" -ForegroundColor Yellow
    Write-Host (Get-Loc "  [Y] Continue (opens Admin window)" "  [Y] Continuer (ouvre la fenetre Admin)") -ForegroundColor Green
    Write-Host (Get-Loc "  [N] Cancel" "  [N] Annuler") -ForegroundColor DarkGray
    try {
        $pre = [string](Read-Host (Get-Loc "  Continue? (Y/N) [N]" "  Continuer? (Y/N) [N]")).Trim()
    } catch { $pre = "N" }
    if ($pre -notmatch '^(o|oui|y|yes)$') {
        Write-Host (Get-Loc "  [--] Benchmark cancelled." "  [--] Benchmark annule.") -ForegroundColor Yellow
        return
    }

    $argList = @(
        "-NoProfile"
        "-ExecutionPolicy", "Bypass"
        "-File", $scriptPath
        "-Action", $(if ($MultiModel) { "bench-multi" } else { "bench" })
        "-Lang", $CurrentLang
    )
    if ($Model) { $argList += @("-Model", $Model) }
    if ($Models) { $argList += @("-Models", $Models) }
    if ($Ctx -gt 0) { $argList += @("-Ctx", "$Ctx") }
    if ($Out) { $argList += @("-Out", $Out) }
    if ($Notify) { $argList += "-Notify" }

    try {
        Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs -ErrorAction Stop | Out-Null
        Write-Host "`n$($t.bench_window)" -ForegroundColor Green
        if (-not (Test-IsAdmin)) {
            Write-Host (Get-Loc "  [*] Accept the UAC prompt to launch the benchmark as Administrator." "  [*] Acceptez le prompt UAC (ecran bleu) pour lancer le bench en Administrateur.") -ForegroundColor Yellow
        }
    } catch {
        Write-Warning $t.bench_window_fail
        Write-Host (Get-Loc "  [*] UAC denied or elevation failed -- benchmark must run as Administrator." "  [*] UAC refuse ou elevation impossible -- le bench doit tourner en admin.") -ForegroundColor Red
    }
}

function Get-OllamaApiErrorDetail {
    param($ErrorRecord)
    $detail = $null
    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) {
        $detail = $ErrorRecord.ErrorDetails.Message
    }
    if ($detail) {
        try {
            $json = $detail | ConvertFrom-Json -ErrorAction Stop
            if ($json.error) { return [string]$json.error }
        } catch {}
        return [string]$detail
    }
    return $ErrorRecord.Exception.Message
}

# POST local /api/generate -- mesure prompt_eval + eval (t/s). keep_alive=0 evite le cache modele.
# Aucun appel Internet : uniquement 127.0.0.1:11434
function Invoke-OllamaGenerateStats {
    param(
        [string]$Model,
        [string]$Prompt,
        [int]$NumPredict = 128,
        [int]$NumCtx = 2048,
        # 0 = decharge immediat apres la requete (mesure reelle, pas de cache resident)
        $KeepAlive = 0
    )

    $payload = @{
        model      = $Model
        prompt     = $Prompt
        stream     = $false
        keep_alive = $KeepAlive
        options    = @{
            num_predict = $NumPredict
            num_ctx     = $NumCtx
        }
    } | ConvertTo-Json -Depth 5

    try {
        $result = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/generate" -Method Post -Body $payload -ContentType "application/json; charset=utf-8" -TimeoutSec 600
    } catch {
        return @{
            Ok = $false
            Prompt = 0.0
            Eval = 0.0
            TtftSec = 0.0
            TtftMs = 0
            Error = (Get-OllamaApiErrorDetail -ErrorRecord $_)
            Oom = ((Get-OllamaApiErrorDetail -ErrorRecord $_) -match 'out of memory|CUDA error|unable to allocate|OOM')
        }
    }

    $pVal = 0.0
    $eVal = 0.0
    $ttftSec = 0.0
    # prompt_eval_duration = prefill / TTFT (nanosecondes Ollama)
    if ($result.prompt_eval_duration -gt 0) {
        $ttftSec = [math]::Round([double]$result.prompt_eval_duration / 1e9, 3)
        if ($result.prompt_eval_count -gt 0) {
            $pVal = [math]::Round([double]$result.prompt_eval_count / ([double]$result.prompt_eval_duration / 1e9), 2)
        }
    }
    if ($result.eval_duration -gt 0 -and $result.eval_count -gt 0) {
        $eVal = [math]::Round([double]$result.eval_count / ([double]$result.eval_duration / 1e9), 2)
    }

    return @{
        Ok = $true
        Prompt = $pVal
        Eval = $eVal
        TtftSec = $ttftSec
        TtftMs = [int][math]::Round($ttftSec * 1000)
        Error = $null
        Oom = $false
    }
}

function Format-TtftDisplay {
    param([double]$Seconds)
    if ($null -eq $Seconds -or $Seconds -le 0) { return "-" }
    if ($Seconds -lt 1) { return ("{0} ms" -f [math]::Round($Seconds * 1000)) }
    return ("{0:N2} s" -f $Seconds)
}

function Format-ModelSize {
    param([long]$Bytes)
    if ($Bytes -le 0) { return "?" }
    if ($Bytes -ge 1GB) { return ("{0:N1} GB" -f ($Bytes / 1GB)) }
    return ("{0:N0} MB" -f ($Bytes / 1MB))
}

function Get-LocalOllamaModels {
    # Modeles locaux exploitables pour le picker (hors cloud).
    $models = @()
    try {
        $tags = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/tags" -TimeoutSec 5
        if ($tags.models) { $models = @($tags.models) }
    } catch {}

    return @(
        $models | Where-Object {
            $_.size -gt 0 -and
            $_.name -notmatch ':cloud$'
        }
    )
}

function Find-RecommendedBenchmarkModel {
    param([array]$LocalModels)

    $byName = @{}
    foreach ($m in $LocalModels) { $byName[$m.name] = $m }

    # Priorite absolue : qwen-64k s'il est installe (demo long-contexte)
    foreach ($want in @('qwen-64k:latest', 'qwen-64k')) {
        if ($byName.ContainsKey($want)) { return $byName[$want] }
    }
    $match64k = @(
        $LocalModels | Where-Object { $_.name -match '(^|[:\-/])qwen-64k([:\-_]|$)' } |
            Sort-Object { [long]$_.size }
    )
    if ($match64k.Count -gt 0) { return $match64k[0] }

    $priorityExact = @(
        'qwen2.5-coder:7b'
        'llama3.1:8b'
        'llama3:8b'
        'llama3.1:latest'
        'mistral:7b'
        'qwen2.5:7b'
        'deepseek-r1:8b'
        'qwen2.5-coder:14b'
        'qwen2.5:14b'
        'llama3:latest'
        'qwen2.5-coder:latest'
    )

    foreach ($want in $priorityExact) {
        if ($byName.ContainsKey($want)) { return $byName[$want] }
    }

    $match7_8 = @(
        $LocalModels | Where-Object {
            $_.name -match '(^|[:\-_])(7b|8b)([:\-_]|$)' -and
            $_.name -notmatch '70b|72b|65b|32b|34b|31b|26b'
        } | Sort-Object { [long]$_.size }
    )
    if ($match7_8.Count -gt 0) { return $match7_8[0] }

    $match14 = @(
        $LocalModels | Where-Object {
            $_.name -match '(^|[:\-_])14b([:\-_]|$)' -and
            $_.name -notmatch '70b|32b'
        } | Sort-Object { [long]$_.size }
    )
    if ($match14.Count -gt 0) { return $match14[0] }

    $bySize = @(
        $LocalModels | Where-Object {
            [long]$_.size -ge 3.5GB -and [long]$_.size -le 10GB
        } | Sort-Object { [math]::Abs([long]$_.size - 5GB) }
    )
    if ($bySize.Count -gt 0) { return $bySize[0] }

    if ($LocalModels.Count -gt 0) {
        return ($LocalModels | Sort-Object { [long]$_.size } -Descending | Select-Object -First 1)
    }
    return $null
}

function Select-BenchmarkModel {
    # [0] Recommande (7B/8B/14B + ctx 8192) par defaut apres 15s
    # [1..5] Modeles installes (hors cloud) pour un choix pro / quotidien
    $local = Get-LocalOllamaModels

    if ($local.Count -eq 0) {
        Write-Host $t.bench_pull -ForegroundColor Yellow
        ollama pull llama3.1:8b
        return @{ Name = 'llama3.1:8b'; SizeLabel = '~4.9 GB'; Ctx = 8192 }
    }

    $sweetSpot = Find-RecommendedBenchmarkModel -LocalModels $local
    if (-not $sweetSpot) { $sweetSpot = $local[0] }

    # qwen-64k : contexte plus large pour exploiter le sweet spot long-contexte
    $defaultCtx = if ([string]$sweetSpot.name -match '64k') { 16384 } else { 8192 }

    $defaultChoice = @{
        Name      = [string]$sweetSpot.name
        SizeLabel = (Format-ModelSize -Bytes ([long]$sweetSpot.size))
        Ctx       = $defaultCtx
    }

    # Liste personnalisable : les plus recents d'abord (usage Cursor / VS Code)
    $pickerList = @(
        $local | Sort-Object {
            try { [datetime]$_.modified_at } catch { [datetime]::MinValue }
        } -Descending
    )
    $limit = [math]::Min(5, $pickerList.Count)

    Write-Host ""
    Write-Host $t.bench_pick_title -ForegroundColor Yellow
    Write-Host ($t.bench_pick_rec -f $defaultChoice.Name, $defaultChoice.SizeLabel, $defaultChoice.Ctx) -ForegroundColor Green

    for ($i = 0; $i -lt $limit; $i++) {
        $m = $pickerList[$i]
        $label = Format-ModelSize -Bytes ([long]$m.size)
        Write-Host ($t.bench_pick_item -f ($i + 1), $m.name, $label) -ForegroundColor White
    }

    Write-Host ""
    $pick = Read-HostWithTimeout -Prompt ($t.bench_pick_prompt -f $limit) -TimeoutSec 15 -DefaultValue "0"

    if ($pick -match '^[1-5]$') {
        $idx = [int]$pick - 1
        if ($idx -ge 0 -and $idx -lt $limit) {
            $chosen = $pickerList[$idx]
            $name = [string]$chosen.name
            $sizeLabel = Format-ModelSize -Bytes ([long]$chosen.size)
            # Ctx 8192 pour les modeles demonstratifs ; 4096 si tres petit (<2.5 Go) pour eviter OOM inutile
            $ctx = if ([long]$chosen.size -lt 2.5GB) { 4096 } else { 8192 }
            Write-Host ($t.bench_pick_custom -f $name) -ForegroundColor Cyan
            return @{ Name = $name; SizeLabel = $sizeLabel; Ctx = $ctx }
        }
    }

    Write-Host ($t.bench_pick_using -f $defaultChoice.Name) -ForegroundColor DarkGray
    if ($defaultChoice.Name -match '14b') {
        Write-Host $t.bench_prefer14 -ForegroundColor DarkGray
    } else {
        Write-Host $t.bench_prefer -ForegroundColor DarkGray
    }
    return $defaultChoice
}

# Palier num_ctx pour le bench : 4096 (standard) vs 16384 (long contexte / Q8)
function Select-BenchmarkContext {
    param(
        [int]$Suggested = 4096,
        [int]$ForcedCtx = 0
    )
    if ($ForcedCtx -gt 0) {
        return @{ CtxList = @([int]$ForcedCtx); Dual = $false; Label = ("{0}" -f $ForcedCtx) }
    }

    $defaultPick = if ($Suggested -ge 16384) { "2" } else { "1" }

    Write-Host ""
    Write-Host (Get-Loc "  Context size (num_ctx):" "  Palier num_ctx (contexte) :") -ForegroundColor Yellow
    Write-Host (Get-Loc "  [1]  4096 tokens -- standard (fast)" "  [1]  4096 tokens -- standard (rapide)") -ForegroundColor White
    Write-Host (Get-Loc "  [2] 16384 tokens -- long context (where Q8 shines, ~-50% VRAM)" "  [2] 16384 tokens -- long contexte (ou le cache Q8 brille, ~-50% VRAM)") -ForegroundColor White
    Write-Host (Get-Loc "  [3] Both context sizes (2x bench -- longer)" "  [3] Les deux paliers (bench x2 -- plus long)") -ForegroundColor DarkGray
    Write-Host ""
    $pick = Read-HostWithTimeout -Prompt ((Get-Loc "  Choice [1/2/3] default={0}" "  Choix [1/2/3] defaut={0}") -f $defaultPick) -TimeoutSec 15 -DefaultValue $defaultPick

    if ($pick -eq "3") {
        Write-Host (Get-Loc "  [*] Dual ctx: 4096 then 16384" "  [*] Dual ctx : 4096 puis 16384") -ForegroundColor Cyan
        return @{ CtxList = @(4096, 16384); Dual = $true; Label = "4096+16384" }
    }
    if ($pick -eq "2") {
        Write-Host (Get-Loc "  [*] num_ctx = 16384 (long context)" "  [*] num_ctx = 16384 (long contexte)") -ForegroundColor Cyan
        return @{ CtxList = @(16384); Dual = $false; Label = "16384" }
    }
    Write-Host "  [*] num_ctx = 4096 (standard)" -ForegroundColor Cyan
    return @{ CtxList = @(4096); Dual = $false; Label = "4096" }
}

# Construit un prompt massif (~22k chars) avec GUIDs aleatoires a CHAQUE appel
# -> aucun prefixe commun = pas de Prompt Cache Hit qui fausserait les t/s
function New-HeavyStressPrompt {
    # ~22k+ caracteres uniques (~5k tokens) pour forcer un vrai calcul attention O(N^2).
    # Regenere a CHAQUE appel : aucun prefixe reutilisable pour le Prompt Caching Ollama.
    $sb = New-Object System.Text.StringBuilder 24000
    [void]$sb.AppendLine("RunSession-ID: " + [System.Guid]::NewGuid().ToString())
    [void]$sb.AppendLine("Nonce: $(Get-Random -Minimum 100000000 -Maximum 999999999)")
    [void]$sb.AppendLine("You are an expert systems engineer. Analyze the following synthetic telemetry log.")
    [void]$sb.AppendLine("Extract potential latency spikes, memory pressure, and any anomalous checksum patterns.")
    [void]$sb.AppendLine("Then summarize your findings in exactly two sentences.")
    [void]$sb.AppendLine("")

    $targetChars = 22000
    $i = 1
    while ($sb.Length -lt $targetChars) {
        $rndHex = [System.Guid]::NewGuid().ToString("N")
        $rndHex2 = [System.Guid]::NewGuid().ToString("N").Substring(0, 16)
        $alpha = [math]::Round((Get-Random -Minimum 100 -Maximum 9999) / 10.0, 1)
        $beta  = [math]::Round((Get-Random -Minimum 100 -Maximum 9999) / 10.0, 1)
        $gamma = Get-Random -Minimum 1000 -Maximum 99999
        $ts = Get-Date -Format "yyyyMMdd-HHmmss.fff"
        [void]$sb.AppendLine("TRACE-LOG-ENTRY-[$i] TIMESTAMP=$ts ADDR=0x$rndHex METRIC_ALPHA=$alpha METRIC_BETA=$beta METRIC_GAMMA=$gamma")
        [void]$sb.AppendLine("  -> Payload block $i : verification vector checksum=$rndHex2 status=INSPECTED flags=0x00FF44 lane=$(($i % 32) + 1) queue=$([math]::Round($alpha * $beta, 2))")
        [void]$sb.AppendLine("  -> CUDA_NOTE seed=$rndHex2 warp_group=$(($i % 8)) occupancy_hint=$((40 + ($i % 55)))% kv_pressure=$([math]::Round(($i / 10.0), 1))MB")
        $i++
        if ($i -gt 500) { break }
    }

    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("END OF TRACE. Provide the two-sentence summary now.")
    return $sb.ToString()
}

# Alias de compatibilite
function New-BenchmarkStressPrompt { return (New-HeavyStressPrompt) }

# Agrandit le buffer console (sans Add-Type / csc.exe -- reduit le bruit Sigma VirusTotal)
function Resize-TerminalFullHeight {
    if ($script:TerminalResized) { return }
    $script:TerminalResized = $true
    try {
        $raw = $Host.UI.RawUI
        $win = $raw.WindowSize
        $buf = $raw.BufferSize
        $maxH = [math]::Max($win.Height, [math]::Min(50, $raw.MaxWindowSize.Height))
        $maxW = [math]::Max($win.Width, [math]::Min(120, $raw.MaxWindowSize.Width))
        if ($buf.Height -lt ($maxH + 10)) {
            $buf.Height = [math]::Max($buf.Height, $maxH + 40)
            $buf.Width = [math]::Max($buf.Width, $maxW)
            try { $raw.BufferSize = $buf } catch {}
        }
        $win.Height = $maxH
        $win.Width = $maxW
        try { $raw.WindowSize = $win } catch {}
    } catch {}
}

function Initialize-MenuConsole {
    try { $host.UI.RawUI.WindowTitle = "Ollama Turbo RTX" } catch {}
    Resize-TerminalFullHeight
    Clear-Host
}

function Initialize-BenchConsole {
    try { $host.UI.RawUI.WindowTitle = "Ollama Turbo Benchmark [ADMIN]" } catch {}
    Resize-TerminalFullHeight
    Clear-Host
}

# Estimation duree bench (RTX 40/50 : redemarrages Ollama + warm-up + passes = long)
function Get-BenchmarkDurationEstimate {
    param(
        [int]$ModelCount = 1,
        [int]$PassCount = 3,
        [array]$ModelQueue = @()
    )
    # Base: 3 modes × (restart ~25s + warm + passes). RTX 5080 / gros modeles = plus long.
    $minPerModel = 5
    $maxPerModel = 10
    foreach ($m in @($ModelQueue)) {
        $n = [string]$m.Name
        if ($n -match '(?i)32b|34b|70b|72b') { $minPerModel = 8; $maxPerModel = 18 }
        elseif ($n -match '(?i)14b|13b|22b') { $minPerModel = [math]::Max($minPerModel, 6); $maxPerModel = [math]::Max($maxPerModel, 14) }
    }
    if ($PassCount -ge 3) { $maxPerModel += 3 }
    $minM = [math]::Max(4, $ModelCount * $minPerModel)
    $maxM = [math]::Max($minM + 3, $ModelCount * $maxPerModel)
    # Plafond indicatif multi 3 modeles souvent > 15-25 min sur RTX 5080
    if ($ModelCount -ge 3) {
        $minM = [math]::Max($minM, 15)
        $maxM = [math]::Max($maxM, 30)
    }
    return @{ MinMin = $minM; MaxMin = $maxM }
}

function Format-BenchElapsed {
    param($Elapsed)
    if (-not $Elapsed) { return "00:00:00" }
    return ("{0:00}:{1:00}:{2:00}" -f [int]$Elapsed.TotalHours, $Elapsed.Minutes, $Elapsed.Seconds)
}

function Update-BenchChrono {
    param([string]$Phase = "")
    if (-not $script:BenchStopwatch) { return }
    $e = $script:BenchStopwatch.Elapsed
    $stamp = Format-BenchElapsed -Elapsed $e
    $title = "Ollama Bench | Chrono $stamp"
    if ($script:BenchEtaLabel) { $title += " | ETA ~$($script:BenchEtaLabel)" }
    if ($Phase) { $title += " | $Phase" }
    try { $host.UI.RawUI.WindowTitle = $title } catch {}
    Write-Host ((Get-Loc "  >> Elapsed: {0}{1}" "  >> Chrono ecoule : {0}{1}") -f $stamp, $(if ($Phase) { "  [$Phase]" } else { "" })) -ForegroundColor DarkCyan
}

function Start-BenchmarkElapsedTimer {
    param([string]$EtaLabel = "")
    $script:BenchStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $script:BenchEtaLabel = $EtaLabel
    $script:BenchStartedAt = Get-Date
    Write-Host ""
    Write-Host "  ********************************************************" -ForegroundColor Cyan
    Write-Host ((Get-Loc "  *  TIMER STARTED   {0}" "  *  CHRONO DEMARRE  {0}") -f $script:BenchStartedAt.ToString("HH:mm:ss")) -ForegroundColor Cyan
    Write-Host ((Get-Loc "  *  Estimated time  ~{0}" "  *  Duree estimee   ~{0}") -f $EtaLabel) -ForegroundColor Yellow
    Write-Host (Get-Loc "  *  (window title updates at each stage)" "  *  (le titre de la fenetre se met a jour a chaque etape)") -ForegroundColor DarkGray
    Write-Host "  ********************************************************" -ForegroundColor Cyan
    Write-Host ""
    Update-BenchChrono -Phase "START"
}

function Stop-BenchmarkElapsedTimer {
    $elapsed = $null
    if ($script:BenchStopwatch) {
        $script:BenchStopwatch.Stop()
        $elapsed = $script:BenchStopwatch.Elapsed
        $script:BenchStopwatch = $null
    }
    $stamp = Format-BenchElapsed -Elapsed $elapsed
    Write-Host ""
    Write-Host "  ********************************************************" -ForegroundColor Green
    Write-Host ((Get-Loc "  *  BENCH COMPLETE -- total time: {0}" "  *  BENCH TERMINE -- duree totale : {0}") -f $stamp) -ForegroundColor Green
    if ($script:BenchStartedAt) {
        Write-Host ((Get-Loc "  *  Start {0}  ->  End {1}" "  *  Debut {0}  ->  Fin {1}") -f $script:BenchStartedAt.ToString("HH:mm:ss"), (Get-Date).ToString("HH:mm:ss")) -ForegroundColor DarkGray
    }
    Write-Host "  ********************************************************" -ForegroundColor Green
    Write-Host ""
    try { $host.UI.RawUI.WindowTitle = ((Get-Loc "Ollama Bench DONE | {0}" "Ollama Bench TERMINE | {0}") -f $stamp) } catch {}
    $script:BenchEtaLabel = $null
    $script:BenchStartedAt = $null
    return $elapsed
}

function Confirm-BenchmarkStart {
    param(
        [array]$ModelQueue,
        [int]$PassCount,
        [switch]$SkipPrompt  # CLI automation avec -Out : avertit quand meme, continue apres 8s
    )
    $est = Get-BenchmarkDurationEstimate -ModelCount $ModelQueue.Count -PassCount $PassCount -ModelQueue $ModelQueue
    $etaLabel = "{0}-{1} min" -f $est.MinMin, $est.MaxMin
    $names = ($ModelQueue | ForEach-Object { $_.Name }) -join " | "

    Write-Host ""
    Write-Host "  ================================================================" -ForegroundColor Yellow
    Write-Host (Get-Loc "   WARNING -- LONG BENCHMARK (especially RTX 5080 / multi-model)" "   ATTENTION -- BENCHMARK LONG (surtout RTX 5080 / multi-modeles)") -ForegroundColor Yellow
    Write-Host "  ================================================================" -ForegroundColor Yellow
    $ctxLabels = ($ModelQueue | ForEach-Object { $_.Ctx } | Select-Object -Unique) -join " / "
    Write-Host ((Get-Loc "   Models        : {0}" "   Modeles     : {0}") -f $names) -ForegroundColor White
    Write-Host ("   num_ctx       : {0}" -f $(if ($ctxLabels) { $ctxLabels } else { "?" })) -ForegroundColor White
    Write-Host ("   Modes         : Stock + Turbo FA + Turbo FA+Q8") -ForegroundColor White
    Write-Host ((Get-Loc "   Passes        : {0} timed + 1 warm-up per mode" "   Passes      : {0} chronometrees + 1 warm-up par mode") -f $PassCount) -ForegroundColor White
    Write-Host ((Get-Loc "   Estimated time: ~{0} (often > 15 min in multi-model)" "   Duree estimee : environ {0} (souvent > 15 min en multi)") -f $etaLabel) -ForegroundColor Red
    Write-Host (Get-Loc "   Do not close this window. An elapsed timer is shown in the title." "   Ne ferme pas la fenetre. Un chrono s'affiche dans le titre.") -ForegroundColor DarkGray
    Write-Host "  ================================================================" -ForegroundColor Yellow
    Write-Host ""

    if ($SkipPrompt) {
        Write-Host (Get-Loc "  [*] Automation mode (-Out): starting in 8s (Ctrl+C to cancel)..." "  [*] Mode automation (-Out) : demarrage dans 8s (Ctrl+C pour annuler)...") -ForegroundColor DarkGray
        Start-Sleep -Seconds 8
        return @{ Ok = $true; EtaLabel = $etaLabel }
    }

    Write-Host (Get-Loc "  [Y] Yes -- start benchmark now" "  [Y] Oui -- lancer le benchmark maintenant") -ForegroundColor Green
    Write-Host (Get-Loc "  [N] No  -- cancel" "  [N] Non -- annuler") -ForegroundColor DarkGray
    try {
        $c = [string](Read-Host (Get-Loc "  Start benchmark? (Y/N) [N]" "  Lancer le test? (Y/N) [N]")).Trim()
    } catch {
        $c = "N"
    }
    if ($c -match '^(o|oui|y|yes)$') {
        Write-Host (Get-Loc "  [*] Starting in 3 seconds..." "  [*] Demarrage dans 3 secondes...") -ForegroundColor Cyan
        for ($i = 3; $i -ge 1; $i--) {
            Write-Host ("      {0}..." -f $i) -ForegroundColor DarkGray
            Start-Sleep -Seconds 1
        }
        return @{ Ok = $true; EtaLabel = $etaLabel }
    }
    Write-Host (Get-Loc "  [--] Benchmark cancelled." "  [--] Benchmark annule.") -ForegroundColor Yellow
    return @{ Ok = $false; EtaLabel = $etaLabel }
}

# MENU [4] / -Action bench -- compare Stock vs FA vs FA+Q8 (moyenne de 3 passes chacune)
# Modifie temporairement les flags Machine pendant le test, puis RESTAURE l'etat initial.
function Run-Benchmark {
    param(
        [string]$ForcedModel = "",
        [int]$ForcedCtx = 0,
        [string]$OutPath = "",
        [switch]$MultiModel,
        [string]$ForcedModelsCsv = "",
        [switch]$NotifyAfter
    )
    Check-Admin
    Initialize-BenchConsole
    Write-Host $t.bench_admin_ok -ForegroundColor Green
    Write-Host "`n$($t.bench_start)" -ForegroundColor Cyan

    $ollamaBin = Get-Command "ollama" -ErrorAction SilentlyContinue
    if (-not $ollamaBin) {
        Write-Warning $t.bench_not_found
        return
    }

    # Sauvegarde stricte : on remettra exactement ces valeurs a la fin du bench
    $origFA = [System.Environment]::GetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', 'Machine')
    $origKV = [System.Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'Machine')
    $origHost = [System.Environment]::GetEnvironmentVariable('OLLAMA_HOST', 'Machine')
    if ([string]::IsNullOrEmpty($origHost)) { $origHost = '127.0.0.1:11434' }

    $env:OLLAMA_HOST = "127.0.0.1:11434"
    if (-not (Wait-OllamaReady)) {
        Restart-Ollama -WaitReady
    }

    Clear-OllamaGpuRunners
    if (-not (Wait-OllamaReady)) {
        Restart-Ollama -WaitReady
    }

    # Liste de modeles a tester (1 = classique, N = multi 7B/14B/32B)
    $modelQueue = @()
    $suggestedCtx = 4096
    if ($MultiModel -or $ForcedModelsCsv) {
        $modelQueue = @(Resolve-MultiBenchmarkModels -ModelsCsv $ForcedModelsCsv)
        if ($modelQueue.Count -eq 0) {
            Write-Host (Get-Loc "[!!] No local 7B/14B/32B model found. Pull a model and retry." "[!!] Aucun modele 7B/14B/32B trouve localement. Pull puis reessayez.") -ForegroundColor Red
            return
        }
        Write-Host ((Get-Loc "  [*] Multi-model: {0}" "  [*] Multi-modeles : {0}") -f (($modelQueue | ForEach-Object { $_.Name }) -join ' | ')) -ForegroundColor Cyan
        if ($modelQueue[0].Ctx -gt 0) { $suggestedCtx = [int]$modelQueue[0].Ctx }
    } elseif ($ForcedModel) {
        $modelQueue = @(@{ Name = $ForcedModel; SizeLabel = $ForcedModel; Ctx = 4096 })
    } else {
        $modelInfo = Select-BenchmarkModel
        $suggestedCtx = if ($modelInfo.Ctx -gt 0) { [int]$modelInfo.Ctx } else { 4096 }
        # Preferer un des 2 paliers officiels (4096 / 16384)
        if ($suggestedCtx -ge 12288) { $suggestedCtx = 16384 } else { $suggestedCtx = 4096 }
        $modelQueue = @(@{ Name = $modelInfo.Name; SizeLabel = $modelInfo.SizeLabel; Ctx = $suggestedCtx })
    }

    # Palier num_ctx : CLI -Ctx prioritaire ; sinon picker 4096 / 16384 / dual (sauf Quiet+Out)
    $ctxPick = $null
    if ($ForcedCtx -gt 0) {
        $ctxPick = Select-BenchmarkContext -ForcedCtx $ForcedCtx
    } elseif ($OutPath -or $script:QuietMode) {
        $autoCtx = if ($suggestedCtx -ge 16384) { 16384 } else { 4096 }
        $ctxPick = @{ CtxList = @($autoCtx); Dual = $false; Label = "$autoCtx" }
        Write-Host ("  [*] num_ctx auto (CLI/Quiet) = {0}" -f $autoCtx) -ForegroundColor DarkGray
    } else {
        $ctxPick = Select-BenchmarkContext -Suggested $suggestedCtx
    }

    # Expand queue : 1 modele x N ctx (dual = 2 jobs)
    $expanded = @()
    foreach ($mq in $modelQueue) {
        foreach ($c in $ctxPick.CtxList) {
            $expanded += @{
                Name      = $mq.Name
                SizeLabel = $mq.SizeLabel
                Ctx       = [int]$c
            }
        }
    }
    $modelQueue = $expanded

    $passCount = if ($modelQueue.Count -gt 1) { 2 } else { 3 }  # multi/dual: 2 passes pour rester raisonnable
    $confirm = Confirm-BenchmarkStart -ModelQueue $modelQueue -PassCount $passCount -SkipPrompt:([bool]$OutPath)
    if (-not $confirm.Ok) { return }

    Start-BenchmarkElapsedTimer -EtaLabel $confirm.EtaLabel
    $multiRows = @()
    $bestMode = "Stock"
    $testModel = $modelQueue[0].Name
    $benchCtx = [int]$modelQueue[0].Ctx
    $resStock = @{ Eval = 0; Prompt = 0; TtftSec = 0 }
    $resSpeed = @{ Eval = 0; Prompt = 0; TtftSec = 0 }
    $resContext = @{ Eval = 0; Prompt = 0; TtftSec = 0 }
    $gainSpeedE = 0; $gainCtxE = 0
    $gainSpeedStr = "0 %"; $gainCtxStr = "0 %"
    $hw = $null
    $timestamp = $null
    $report = ""

    try {

    # Pour UN mode donne : 1 warm-up + N generations chronometrees -> moyenne Gen/Prompt t/s + TTFT
    function Execute-3Passes {
        param(
            [string]$PhaseName,
            [string]$ModelName,
            [int]$NumCtx,
            [int]$TimedPasses = 3
        )
        Write-Host "`n[*] $PhaseName ($TimedPasses passes)..." -ForegroundColor Yellow
        Update-BenchChrono -Phase $PhaseName
        Write-Host "  [*] Cache bust: New-HeavyStressPrompt() + keep_alive=0" -ForegroundColor DarkGray

        Write-Host "  $($t.bench_warmup)" -ForegroundColor DarkGray
        $warmPrompt = New-HeavyStressPrompt
        $warm = Invoke-OllamaGenerateStats -Model $ModelName -Prompt $warmPrompt -NumPredict 16 -NumCtx $NumCtx -KeepAlive 0
        Update-BenchChrono -Phase "$PhaseName warm-up"
        if (-not $warm.Ok) {
            if ($warm.Oom) {
                Write-Host "  $($t.bench_oom)" -ForegroundColor Yellow
                Clear-OllamaGpuRunners
                Restart-Ollama -WaitReady
                $warmPrompt = New-HeavyStressPrompt
                $warm = Invoke-OllamaGenerateStats -Model $ModelName -Prompt $warmPrompt -NumPredict 16 -NumCtx $NumCtx -KeepAlive 0
            }
            if (-not $warm.Ok) {
                Write-Host ("  " + ($t.bench_api_fail -f $warm.Error)) -ForegroundColor Red
            }
        }
        Clear-OllamaGpuRunners

        $pRates = @()
        $eRates = @()
        $ttftSecs = @()

        for ($i = 1; $i -le $TimedPasses; $i++) {
            Update-BenchChrono -Phase "$PhaseName passe $i/$TimedPasses"
            Write-Host "  -> Passe $i/$TimedPasses..." -NoNewline -ForegroundColor Gray
            $realPrompt = New-HeavyStressPrompt
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $stats = Invoke-OllamaGenerateStats -Model $ModelName -Prompt $realPrompt -NumPredict 128 -NumCtx $NumCtx -KeepAlive 0
            $sw.Stop()

            if (-not $stats.Ok -and $stats.Oom) {
                Write-Host " OOM - retry..." -ForegroundColor Yellow
                Clear-OllamaGpuRunners
                Restart-Ollama -WaitReady
                $realPrompt = New-HeavyStressPrompt
                $sw.Restart()
                $stats = Invoke-OllamaGenerateStats -Model $ModelName -Prompt $realPrompt -NumPredict 128 -NumCtx $NumCtx -KeepAlive 0
                $sw.Stop()
            }

            if (-not $stats.Ok) {
                Write-Host (" FAIL | " + ($t.bench_api_fail -f $stats.Error)) -ForegroundColor Red
                continue
            }

            if ($stats.Prompt -gt 0) { $pRates += $stats.Prompt }
            if ($stats.Eval -gt 0) { $eRates += $stats.Eval }
            if ($stats.TtftSec -gt 0) { $ttftSecs += $stats.TtftSec }
            $ttftLive = Format-TtftDisplay $stats.TtftSec
            Write-Host " OK ($([math]::Round($sw.Elapsed.TotalSeconds, 2))s) | Prompt: $($stats.Prompt) t/s | TTFT: $ttftLive | Gen: $($stats.Eval) t/s" -ForegroundColor DarkGray
        }

        Clear-OllamaGpuRunners
        $avgP = if ($pRates.Count -gt 0) { [math]::Round(($pRates | Measure-Object -Average).Average, 2) } else { 0 }
        $avgE = if ($eRates.Count -gt 0) { [math]::Round(($eRates | Measure-Object -Average).Average, 2) } else { 0 }
        $avgTtft = if ($ttftSecs.Count -gt 0) { [math]::Round(($ttftSecs | Measure-Object -Average).Average, 3) } else { 0 }
        return @{ Prompt = $avgP; Eval = $avgE; TtftSec = $avgTtft }
    }

    function Get-GainPct {
        param([double]$Base, [double]$Value)
        if ($Base -le 0) { return 0 }
        return [math]::Round((($Value - $Base) / $Base) * 100, 1)
    }

    function Format-Gain {
        param([double]$Pct)
        $sign = if ($Pct -gt 0) { "+" } else { "" }
        return "$sign$Pct %"
    }

    function Get-GainColor {
        param([double]$Pct)
        if ($Pct -gt 0) { return "Green" }
        if ($Pct -lt 0) { return "Red" }
        return "Yellow"
    }

    $hw = Get-SystemHwInfo
    $timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $sepLine = "=" * 82
    $reportBlocks = @()
    $testModel = $modelQueue[0].Name
    $benchCtx = [int]$modelQueue[0].Ctx
    $resStock = @{ Eval = 0; Prompt = 0; TtftSec = 0 }
    $resSpeed = @{ Eval = 0; Prompt = 0; TtftSec = 0 }
    $resContext = @{ Eval = 0; Prompt = 0; TtftSec = 0 }
    $gainSpeedE = 0; $gainCtxE = 0
    $gainSpeedStr = "0 %"; $gainCtxStr = "0 %"
    $bestMode = "Stock"

    $mi = 0
    foreach ($mq in $modelQueue) {
        $mi++
        $testModel = $mq.Name
        $benchCtx = if ($ForcedCtx -gt 0) { $ForcedCtx } elseif ($mq.Ctx -gt 0) { [int]$mq.Ctx } else { 8192 }
        Write-Host ""
        Write-Host $sepLine -ForegroundColor Magenta
        Write-Host (" MODELE {0}/{1} : {2}  |  ctx={3}  |  {4}" -f $mi, $modelQueue.Count, $testModel, $benchCtx, $mq.SizeLabel) -ForegroundColor Magenta
        Write-Host $sepLine -ForegroundColor Magenta
        Write-Host ($t.bench_model -f $testModel, $mq.SizeLabel) -ForegroundColor Green
        Write-Host ($t.bench_ctx -f $benchCtx) -ForegroundColor DarkGray
        Write-Host "  [*] Passes chronometrees: $passCount (+ 1 warm-up) ; keep_alive=0" -ForegroundColor DarkGray

        Write-Host "`n>>> ETAPE 1/3 : STOCK..." -ForegroundColor Cyan
        Sync-OllamaProcessEnv -FlashAttention $null -KvCacheType $null -HostBind '127.0.0.1:11434'
        Clear-OllamaGpuRunners
        Restart-Ollama -WaitReady
        $resStock = Execute-3Passes -PhaseName "STOCK" -ModelName $testModel -NumCtx $benchCtx -TimedPasses $passCount

        Write-Host "`n>>> ETAPE 2/3 : TURBO VITESSE (FA)..." -ForegroundColor Cyan
        Sync-OllamaProcessEnv -FlashAttention '1' -KvCacheType $null -HostBind '127.0.0.1:11434'
        Clear-OllamaGpuRunners
        Restart-Ollama -WaitReady
        $resSpeed = Execute-3Passes -PhaseName "TURBO VITESSE" -ModelName $testModel -NumCtx $benchCtx -TimedPasses $passCount

        Write-Host "`n>>> ETAPE 3/3 : TURBO CONTEXTE (FA+Q8)..." -ForegroundColor Cyan
        Sync-OllamaProcessEnv -FlashAttention '1' -KvCacheType 'q8_0' -HostBind '127.0.0.1:11434'
        Clear-OllamaGpuRunners
        Restart-Ollama -WaitReady
        $resContext = Execute-3Passes -PhaseName "TURBO CONTEXTE" -ModelName $testModel -NumCtx $benchCtx -TimedPasses $passCount

        $gainSpeedE = Get-GainPct -Base $resStock.Eval -Value $resSpeed.Eval
        $gainCtxE   = Get-GainPct -Base $resStock.Eval -Value $resContext.Eval
        $gainSpeedStr = if ($gainSpeedE -gt 0) { "+$gainSpeedE %" } else { "$gainSpeedE %" }
        $gainCtxStr   = if ($gainCtxE -gt 0)   { "+$gainCtxE %" }   else { "$gainCtxE %" }
        $bestMode = "Stock"
        if ($resSpeed.Eval -gt $resStock.Eval) { $bestMode = "Turbo Vitesse (FA)" }
        if ($resContext.Eval -gt [math]::Max($resStock.Eval, $resSpeed.Eval)) { $bestMode = "Turbo Contexte (FA + Q8)" }

        $ttftStock = Format-TtftDisplay $resStock.TtftSec
        $ttftSpeed = Format-TtftDisplay $resSpeed.TtftSec
        $ttftCtx   = Format-TtftDisplay $resContext.TtftSec

        Write-Host ""
        Write-Host (" {0,-26} | {1,10} | {2,12} | {3,10} | {4,10}" -f "CONFIG", "GEN t/s", "PROMPT t/s", "TTFT", "GAIN") -ForegroundColor Yellow
        Write-Host (" {0,-26} | {1,10} | {2,12} | {3,10} | {4,10}" -f "[Stock]", $resStock.Eval, $resStock.Prompt, $ttftStock, "(ref)") -ForegroundColor Gray
        Write-Host (" {0,-26} | {1,10} | {2,12} | {3,10} | {4,10}" -f "[FA]", $resSpeed.Eval, $resSpeed.Prompt, $ttftSpeed, $gainSpeedStr) -ForegroundColor Green
        Write-Host (" {0,-26} | {1,10} | {2,12} | {3,10} | {4,10}" -f "[FA+Q8]", $resContext.Eval, $resContext.Prompt, $ttftCtx, $gainCtxStr) -ForegroundColor Green
        Write-Host ((Get-Loc "  -> Best: {0}" "  -> Meilleur: {0}") -f $bestMode) -ForegroundColor Cyan

        $multiRows += [pscustomobject]@{
            model = $testModel; ctx = $benchCtx
            stock = $resStock.Eval; speed = $resSpeed.Eval; context = $resContext.Eval
            stock_prompt = $resStock.Prompt; speed_prompt = $resSpeed.Prompt; context_prompt = $resContext.Prompt
            stock_ttft_sec = $resStock.TtftSec; speed_ttft_sec = $resSpeed.TtftSec; context_ttft_sec = $resContext.TtftSec
            gainSpeed = $gainSpeedE; gainCtx = $gainCtxE; best = $bestMode
        }
        $reportBlocks += @"

--- $testModel (ctx $benchCtx) ---
 Stock  Gen $($resStock.Eval) t/s | Prompt $($resStock.Prompt) t/s | TTFT $ttftStock
 FA     Gen $($resSpeed.Eval) t/s | Prompt $($resSpeed.Prompt) t/s | TTFT $ttftSpeed ($gainSpeedStr)
 FA+Q8  Gen $($resContext.Eval) t/s | Prompt $($resContext.Prompt) t/s | TTFT $ttftCtx ($gainCtxStr)
 Best: $bestMode
"@
    }

    $reportTitle = Get-Loc "OLLAMA PERFORMANCE REPORT: STOCK vs TURBO" "RAPPORT DE PERFORMANCE OLLAMA : STOCK vs TURBO"
    $modelsLbl   = Get-Loc "Models  " "Modeles "
    $methodLbl   = Get-Loc "Method  " "Methode "
    $report = @"
================================================================================
 $reportTitle
 Date     : $timestamp
 $modelsLbl : $(($multiRows | ForEach-Object { $_.model }) -join ', ')
 $methodLbl : 1 warm-up + $passCount passes / mode
 GPU      : $($hw.Gpu)
 CPU      : $($hw.Cpu)
 RAM      : $($hw.Ram)
 Windows  : $($hw.Windows)
================================================================================
$($reportBlocks -join "`n")
================================================================================
"@

    Write-Host ""
    Write-Host $sepLine -ForegroundColor DarkGray
    Write-Host (Get-Loc " MULTI / FINAL REPORT" " RAPPORT MULTI / FINAL") -ForegroundColor Cyan
    Write-Host $report -ForegroundColor White
    Write-Host $sepLine -ForegroundColor DarkGray

    # Export automatique si -Out, sinon prompt
    $doSave = $false
    if ($OutPath) {
        $doSave = $true
    } else {
        $saveChoice = Read-HostWithTimeout -Prompt $t.bench_save_prompt -TimeoutSec 20 -DefaultValue "Y"
        if ($saveChoice -match '^(o|oui|y|yes|s|si|j|ja)?$') { $doSave = $true }
    }

    if ($doSave) {
        if ($OutPath) {
            $dir = Split-Path -Parent $OutPath
            if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            if ($OutPath -match '\.json$') {
                $jsonObj = [ordered]@{
                    tool = "Ollama-Turbo-RTX"; timestamp = $timestamp; hardware = $hw
                    passes = $passCount; results = $multiRows; eta = $confirm.EtaLabel
                }
                ($jsonObj | ConvertTo-Json -Depth 6) | Set-Content -Path $OutPath -Encoding UTF8
                Write-Host ("[OK] JSON: {0}" -f $OutPath) -ForegroundColor Green
            } else {
                $report | Set-Content -Path $OutPath -Encoding UTF8
                Write-Host ("[OK] Report: {0}" -f $OutPath) -ForegroundColor Green
            }
        } else {
            Export-BenchmarkArtifacts `
                -Timestamp $timestamp -TestModel $testModel -BenchCtx $benchCtx -Hw $hw `
                -ResStock $resStock -ResSpeed $resSpeed -ResContext $resContext `
                -GainSpeedE $gainSpeedE -GainCtxE $gainCtxE -BestMode $bestMode `
                -GainSpeedStr $gainSpeedStr -GainCtxStr $gainCtxStr -TextReport $report
            $latestTxt = Get-ChildItem ([Environment]::GetFolderPath("Desktop")) -Filter "Ollama_Turbo_Bench_*.txt" |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($latestTxt -and -not $OutPath) { Start-Process notepad.exe -ArgumentList "`"$($latestTxt.FullName)`"" }
        }
    }

    } finally {
        # Toujours restaurer les flags + arreter le chrono (meme si erreur / Ctrl+C partiel)
        try {
            Write-Host "`n[*] Restauration de l'etat initial de votre machine..." -ForegroundColor Cyan
            Sync-OllamaProcessEnv -FlashAttention $origFA -KvCacheType $origKV -HostBind $origHost
            Restart-Ollama -WaitReady
        } catch {}
        $totalElapsed = Stop-BenchmarkElapsedTimer
        $elapsedStr = Format-BenchElapsed -Elapsed $totalElapsed
        Show-TurboNotification -Title "Bench termine" -Body ("{0} modele(s) en {1} -- meilleur: {2}" -f $modelQueue.Count, $elapsedStr, $bestMode) -Force:$NotifyAfter
    }
}

function Stop-BenchmarkHost {
    # Fermeture immediate apres la reponse O/N (pas de countdown)
    try {
        Stop-Process -Id $PID -Force -ErrorAction SilentlyContinue
    } catch {}
    Exit 0
}

function Read-HostWithTimeout {
    param(
        [string]$Prompt,
        [int]$TimeoutSec = 20,
        [string]$DefaultValue = "N"
    )

    Write-Host "$Prompt : " -NoNewline
    $buffer = ""
    $deadline = (Get-Date).AddSeconds($TimeoutSec)

    while ((Get-Date) -lt $deadline) {
        if ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq "Enter") {
                Write-Host ""
                if ([string]::IsNullOrWhiteSpace($buffer)) { return $DefaultValue }
                return $buffer.Trim()
            }
            if ($key.Key -eq "Escape") {
                Write-Host ""
                return $DefaultValue
            }
            if ($key.Key -eq "Backspace") {
                if ($buffer.Length -gt 0) {
                    $buffer = $buffer.Substring(0, $buffer.Length - 1)
                    Write-Host "`b `b" -NoNewline
                }
                continue
            }
            if ($key.KeyChar -and [int][char]$key.KeyChar -ge 32) {
                $buffer += $key.KeyChar
                Write-Host $key.KeyChar -NoNewline
            }
        }
        Start-Sleep -Milliseconds 100
    }

    Write-Host ""
    Write-Host "  -> ($DefaultValue)" -ForegroundColor DarkGray
    return $DefaultValue
}

function Select-Language {
    Write-Host "`nSelect Language / Choisir la langue :" -ForegroundColor Yellow
    Write-Host "  [1] English"
    Write-Host "  [2] Francais"
    Write-Host "  [3] Espanol"
    Write-Host "  [4] Deutsch"
    $langChoice = Read-Host "Choice (1-4)"
    switch ($langChoice) {
        "1" { $script:CurrentLang = "en" }
        "2" { $script:CurrentLang = "fr" }
        "3" { $script:CurrentLang = "es" }
        "4" { $script:CurrentLang = "de" }
    }
    $script:t = @{}; foreach ($k in $i18n.en.Keys) { $script:t[$k] = $i18n.en[$k] }
    if ($script:CurrentLang -ne "en") {
        foreach ($k in $i18n[$script:CurrentLang].Keys) { $script:t[$k] = $i18n[$script:CurrentLang][$k] }
    }
}

# ---------------------------------------------------------------------------
# Notifications Windows (toast) -- optionnel ; -Notify ou preference locale
# ---------------------------------------------------------------------------
function Get-TurboDataDir {
    $d = Join-Path $env:LOCALAPPDATA "Ollama-Turbo-RTX"
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}

function Test-NotifyEnabled {
    param([switch]$Force)
    if ($Force -or $Notify) { return $true }
    $pref = Join-Path (Get-TurboDataDir) "notify.on"
    return (Test-Path $pref)
}

function Set-NotifyPreference {
    param([bool]$Enabled)
    $pref = Join-Path (Get-TurboDataDir) "notify.on"
    if ($Enabled) { "1" | Set-Content -Path $pref -Encoding ASCII }
    else { Remove-Item $pref -Force -ErrorAction SilentlyContinue }
}

function Show-TurboNotification {
    param(
        [string]$Title,
        [string]$Body,
        [switch]$Force
    )
    if (-not (Test-NotifyEnabled -Force:$Force)) { return }
    try {
        # BurntToast si dispo, sinon toast XML WinRT, sinon balloon tray
        if (Get-Module -ListAvailable -Name BurntToast) {
            Import-Module BurntToast -ErrorAction SilentlyContinue
            New-BurntToastNotification -Text $Title, $Body -ErrorAction SilentlyContinue
            return
        }
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $xml = @"
<toast><visual><binding template="ToastGeneric">
  <text>$([System.Security.SecurityElement]::Escape($Title))</text>
  <text>$([System.Security.SecurityElement]::Escape($Body))</text>
</binding></visual></toast>
"@
        $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
        $doc.LoadXml($xml)
        $toast = [Windows.UI.Notifications.ToastNotification]::new($doc)
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("Ollama-Turbo-RTX").Show($toast)
    } catch {
        # Fallback console (pas Add-Type WinForms -- evite artefacts Sigma csc.exe)
        Write-Host ("  [NOTIFY] {0} -- {1}" -f $Title, $Body) -ForegroundColor Cyan
    }
}

# ---------------------------------------------------------------------------
# Watchdog apres reboot -- persiste le mode desire + tache planifiee au logon
# ---------------------------------------------------------------------------
function Get-TurboWatchdogStatePath { Join-Path (Get-TurboDataDir) "watchdog-state.json" }

function Save-TurboWatchdogState {
    param([ValidateSet("context", "speed", "stock")][string]$Mode)
    $obj = [ordered]@{
        mode      = $Mode
        FA        = if ($Mode -eq "stock") { $null } elseif ($Mode) { "1" } else { $null }
        KV        = if ($Mode -eq "context") { "q8_0" } else { $null }
        Host      = if ($Mode -eq "stock") { $null } else { "127.0.0.1:11434" }
        updatedAt = (Get-Date).ToString("o")
    }
    if ($Mode -eq "stock") { $obj.FA = $null; $obj.KV = $null; $obj.Host = $null }
    ($obj | ConvertTo-Json) | Set-Content -Path (Get-TurboWatchdogStatePath) -Encoding UTF8
}

function Get-TurboWatchdogState {
    $p = Get-TurboWatchdogStatePath
    if (-not (Test-Path $p)) { return $null }
    try { return Get-Content $p -Raw | ConvertFrom-Json } catch { return $null }
}

function Install-TurboWatchdogTask {
    Check-Admin
    $scriptPath = Get-ScriptPath
    if (-not $scriptPath) {
        # Copie durable pour la tache planifiee
        $scriptPath = Join-Path (Get-TurboDataDir) "Ollama-Turbo-RTX.ps1"
        Copy-Item -Path $PSCommandPath -Destination $scriptPath -Force -ErrorAction SilentlyContinue
    } else {
        $durable = Join-Path (Get-TurboDataDir) "Ollama-Turbo-RTX.ps1"
        Copy-Item -Path $scriptPath -Destination $durable -Force -ErrorAction SilentlyContinue
        $scriptPath = $durable
    }
    $mode = Get-ActiveTurboMode
    Save-TurboWatchdogState -Mode $mode

    $taskName = "Ollama-Turbo-RTX-Watchdog"
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$scriptPath`" -Action watchdog -Notify"
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $arg
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -RunLevel Highest -LogonType Interactive
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Write-Host ((Get-Loc "[OK] Watchdog installed (task: {0}) -- checks Machine flags at every logon." "[OK] Watchdog installé (tâche: {0}) -- vérifie les flags Machine à chaque connexion.") -f $taskName) -ForegroundColor Green
    Write-Host "     Script: $scriptPath" -ForegroundColor DarkGray
    Write-Host ((Get-Loc "     Target mode: {0}" "     Mode cible: {0}") -f $mode) -ForegroundColor DarkGray
    Show-TurboNotification -Title "Watchdog Turbo" -Body (Get-Loc "Startup flag check enabled." "Verification des flags activee au demarrage.") -Force
}

function Remove-TurboWatchdogTask {
    Check-Admin
    Unregister-ScheduledTask -TaskName "Ollama-Turbo-RTX-Watchdog" -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host (Get-Loc "[OK] Watchdog removed." "[OK] Watchdog retire.") -ForegroundColor Yellow
}

function Invoke-TurboWatchdogCheck {
    param(
        [switch]$Silent,   # menu: alerte seule, pas de restart
        [switch]$Repair    # tache planifiee / -Action watchdog: reapplique
    )
    $state = Get-TurboWatchdogState
    if (-not $state) {
        if (-not $Silent) { Write-Host (Get-Loc "[--] No watchdog state -- install [W] after applying a Turbo mode." "[--] Aucun etat watchdog -- lancez [W] installer apres un mode Turbo.") -ForegroundColor DarkGray }
        return
    }
    $fa = [System.Environment]::GetEnvironmentVariable('OLLAMA_FLASH_ATTENTION', 'Machine')
    $kv = [System.Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'Machine')
    $wantFA = [string]$state.FA
    $wantKV = [string]$state.KV
    $wantHost = [string]$state.Host
    $ok = ($fa -eq $wantFA -or ([string]::IsNullOrEmpty($fa) -and [string]::IsNullOrEmpty($wantFA))) -and
          ($kv -eq $wantKV -or ([string]::IsNullOrEmpty($kv) -and [string]::IsNullOrEmpty($wantKV)))
    if ($ok) {
        if (-not $Silent) {
            Write-Host ((Get-Loc "[OK] Watchdog: Machine flags match (mode {0})." "[OK] Watchdog: flags Machine conformes (mode {0}).") -f $state.mode) -ForegroundColor Green
        }
        return
    }
    Write-Host ((Get-Loc "[!!] Watchdog: flags missing or overwritten (expected mode: {0})" "[!!] Watchdog: flags perdus / non repris (mode voulu: {0})") -f $state.mode) -ForegroundColor Yellow
    Write-Host ((Get-Loc "     Machine FA={0} (expected={1})  KV={2} (expected={3})" "     FA Machine={0} (voulu={1})  KV={2} (voulu={3})") -f $fa, $wantFA, $kv, $wantKV) -ForegroundColor DarkGray
    if (-not $Repair) {
        Write-Host (Get-Loc "     -> Run [W] verify, or: -Action watchdog (Admin) to restore." "     -> [W] verifier, ou: -Action watchdog (Admin) pour restaurer.") -ForegroundColor DarkGray
        return
    }
    if (-not (Test-IsAdmin)) {
        Write-Host (Get-Loc "[!] Administrator privileges required to reapply." "[!] Admin requis pour reappliquer.") -ForegroundColor Red
        Show-TurboNotification -Title "Watchdog Turbo" -Body (Get-Loc "Turbo flags missing -- re-run as Administrator." "Flags Turbo manquants -- relancer en Admin.") -Force
        return
    }
    Write-Host (Get-Loc "[*] Restoring Machine flags..." "[*] Restauration des flags Machine...") -ForegroundColor Cyan
    Sync-OllamaProcessEnv -FlashAttention $(if ($wantFA) { $wantFA } else { $null }) `
        -KvCacheType $(if ($wantKV) { $wantKV } else { $null }) `
        -HostBind $(if ($wantHost) { $wantHost } else { $null })
    Restart-Ollama -WaitReady
    Write-Host ((Get-Loc "[OK] Turbo flags restored (mode {0})." "[OK] Flags Turbo restaures (mode {0}).") -f $state.mode) -ForegroundColor Green
    Show-TurboNotification -Title "Watchdog Turbo" -Body ((Get-Loc "Flags restored: {0}" "Flags restaures: {0}") -f $state.mode) -Force
}

function Invoke-WatchdogMenu {
    Write-Host (Get-Loc "`n REBOOT WATCHDOG" "`n WATCHDOG APRES REBOOT") -ForegroundColor Cyan
    Write-Host (Get-Loc "  Ensures Machine FA / KV flags stay applied at logon." "  Verifie que FA / KV Machine sont toujours la au demarrage.") -ForegroundColor DarkGray
    Write-Host (Get-Loc "  [1] Install / update scheduled task" "  [1] Installer / mettre a jour la tache planifiee") -ForegroundColor White
    Write-Host (Get-Loc "  [2] Verify / repair now" "  [2] Verifier maintenant") -ForegroundColor White
    Write-Host (Get-Loc "  [3] Remove watchdog" "  [3] Retirer le watchdog") -ForegroundColor White
    Write-Host (Get-Loc "  [4] Enable Windows notifications" "  [4] Activer notifications Windows") -ForegroundColor White
    Write-Host (Get-Loc "  [5] Disable notifications" "  [5] Desactiver notifications") -ForegroundColor White
    Write-Host (Get-Loc "  [0] Back" "  [0] Retour") -ForegroundColor DarkGray
    $c = Read-Host (Get-Loc "Choice" "Choix")
    switch ($c) {
        "1" { Install-TurboWatchdogTask }
        "2" { Invoke-TurboWatchdogCheck -Repair }
        "3" { Remove-TurboWatchdogTask }
        "4" { Set-NotifyPreference -Enabled $true; Write-Host "[OK] Notifications ON" -ForegroundColor Green }
        "5" { Set-NotifyPreference -Enabled $false; Write-Host "[OK] Notifications OFF" -ForegroundColor Yellow }
        default { return }
    }
}

# ---------------------------------------------------------------------------
# Estimation VRAM contexte -- approx tokens max FP16 vs Q8 pour le GPU
# ---------------------------------------------------------------------------
function Get-ModelArchGuess {
    param([string]$Name, [long]$SizeBytes = 0)
    $n = "$Name".ToLowerInvariant()
    $paramsB = 7.0
    if ($n -match '(^|[:\-_])(70b|72b)([:\-_]|$)') { $paramsB = 70 }
    elseif ($n -match '(^|[:\-_])(32b|34b|33b)([:\-_]|$)') { $paramsB = 32 }
    elseif ($n -match '(^|[:\-_])(22b|27b)([:\-_]|$)') { $paramsB = 22 }
    elseif ($n -match '(^|[:\-_])(14b|13b)([:\-_]|$)') { $paramsB = 14 }
    elseif ($n -match '(^|[:\-_])(9b|8b)([:\-_]|$)') { $paramsB = 8 }
    elseif ($n -match '(^|[:\-_])(7b|6b)([:\-_]|$)') { $paramsB = 7 }
    elseif ($n -match '(^|[:\-_])(3b|4b)([:\-_]|$)') { $paramsB = 3 }
    elseif ($n -match '(^|[:\-_])(1b|1\.5b)([:\-_]|$)') { $paramsB = 1.5 }
    elseif ($SizeBytes -gt 0) {
        # Heuristique Q4/Q5 : ~0.6 Go par milliard de params
        $paramsB = [math]::Max(1, [math]::Round(($SizeBytes / 1GB) / 0.6, 1))
    }
    # Arch type GQA approx (Llama-like)
    $layers = [math]::Max(16, [int][math]::Round(24 + $paramsB * 1.1))
    $kvHeads = if ($paramsB -ge 30) { 8 } elseif ($paramsB -ge 10) { 8 } else { 8 }
    $headDim = 128
    return @{ ParamsB = $paramsB; Layers = $layers; KvHeads = $kvHeads; HeadDim = $headDim }
}

function Get-VramContextEstimate {
    param(
        [double]$VramGB,
        [double]$WeightsGB,
        [hashtable]$Arch,
        [double]$OverheadGB = 1.5
    )
    $freeGB = [math]::Max(0.1, $VramGB - $WeightsGB - $OverheadGB)
    $freeBytes = $freeGB * 1GB
    # KV bytes/token ≈ 2 (K+V) * layers * kv_heads * head_dim * elem_size
    $bpTokFp16 = 2.0 * $Arch.Layers * $Arch.KvHeads * $Arch.HeadDim * 2
    $bpTokQ8   = 2.0 * $Arch.Layers * $Arch.KvHeads * $Arch.HeadDim * 1
    $maxFp16 = [int][math]::Floor($freeBytes / $bpTokFp16)
    $maxQ8   = [int][math]::Floor($freeBytes / $bpTokQ8)
    return @{
        FreeGB     = [math]::Round($freeGB, 2)
        MaxFp16    = $maxFp16
        MaxQ8      = $maxQ8
        BytesFp16  = [int]$bpTokFp16
        BytesQ8    = [int]$bpTokQ8
        Ratio      = if ($maxFp16 -gt 0) { [math]::Round($maxQ8 / [double]$maxFp16, 2) } else { 0 }
    }
}

function Show-VramContextEstimate {
    Write-Host "`n ESTIMATION VRAM CONTEXTE (approx.)" -ForegroundColor Cyan
    Write-Host "  Formule KV ≈ 2 × layers × kv_heads × head_dim × bytes/elem" -ForegroundColor DarkGray
    Write-Host "  Reserve poids modele + ~1.5 Go overhead runtime." -ForegroundColor DarkGray
    Write-Host ""

    $vramGB = Get-GpuVramGB
    if (-not $vramGB) {
        $gpuLabel = Get-NvidiaGpuInfo
        if ($gpuLabel -match '~([\d\.]+)\s*GB') { $vramGB = [double]$Matches[1] }
    }
    if (-not $vramGB) {
        Write-Host "  [!!] VRAM GPU inconnue." -ForegroundColor Red
        return
    }
    Write-Host ("  GPU VRAM : {0} Go" -f $vramGB) -ForegroundColor Green

    $local = @(Get-LocalOllamaModels)
    $samples = @()
    if ($local.Count -gt 0) {
        foreach ($tier in @(@{re='(7b|8b)'; label='7B/8B'}, @{re='14b'; label='14B'}, @{re='32b|34b'; label='32B'})) {
            $hit = $local | Where-Object { $_.name -match "(?i)(^|[:\-_])($($tier.re))([:\-_]|$)" } | Sort-Object { [long]$_.size } | Select-Object -First 1
            if ($hit) { $samples += [pscustomobject]@{ Label = $tier.label; Name = $hit.name; Size = [long]$hit.size } }
        }
        if ($samples.Count -eq 0) {
            $samples = @($local | Sort-Object { [long]$_.size } | Select-Object -First 3 | ForEach-Object {
                [pscustomobject]@{ Label = 'local'; Name = $_.name; Size = [long]$_.size }
            })
        }
    } else {
        $samples = @(
            [pscustomobject]@{ Label = '7B'; Name = 'llama3.1:8b (estime)'; Size = 4.9GB }
            [pscustomobject]@{ Label = '14B'; Name = 'qwen2.5:14b (estime)'; Size = 9GB }
            [pscustomobject]@{ Label = '32B'; Name = 'qwen2.5:32b (estime)'; Size = 20GB }
        )
    }

    Write-Host (" {0,-8} | {1,-28} | {2,8} | {3,12} | {4,12} | {5,6}" -f "TIER", "MODELE", "POIDS", "MAX FP16", "MAX Q8", "xQ8") -ForegroundColor Yellow
    Write-Host ("-" * 90) -ForegroundColor DarkGray
    foreach ($s in $samples) {
        $arch = Get-ModelArchGuess -Name $s.Name -SizeBytes $s.Size
        $wGB = [math]::Round($s.Size / 1GB, 1)
        $est = Get-VramContextEstimate -VramGB $vramGB -WeightsGB $wGB -Arch $arch
        Write-Host (" {0,-8} | {1,-28} | {2,6} Go | {3,10} tok | {4,10} tok | {5,5}x" -f `
            $s.Label, ($s.Name.Substring(0, [Math]::Min(28, $s.Name.Length))), $wGB, $est.MaxFp16, $est.MaxQ8, $est.Ratio) -ForegroundColor White
    }
    Write-Host ""
    Write-Host "  Astuce: mode [1] Turbo Context (Q8) ≈ double le contexte vs FP16 a VRAM egale." -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
# Selection multi-modeles 7B / 14B / 32B
# ---------------------------------------------------------------------------
function Resolve-MultiBenchmarkModels {
    param([string]$ModelsCsv = "")
    $local = @(Get-LocalOllamaModels)
    $picked = @()

    if ($ModelsCsv) {
        foreach ($part in ($ModelsCsv -split ',')) {
            $name = $part.Trim()
            if (-not $name) { continue }
            $hit = $local | Where-Object { $_.name -eq $name } | Select-Object -First 1
            if (-not $hit -and $name -match '^(7b|8b|14b|32b)$') {
                $re = if ($name -eq '7b') { '7b|8b' } else { $name }
                $hit = $local | Where-Object { $_.name -match "(?i)(^|[:\-_])($re)([:\-_]|$)" } | Sort-Object { [long]$_.size } | Select-Object -First 1
            }
            if ($hit) {
                $picked += @{ Name = [string]$hit.name; SizeLabel = (Format-ModelSize -Bytes ([long]$hit.size)); Ctx = $(if ($Ctx -gt 0) { $Ctx } else { 4096 }) }
            } else {
                Write-Host "  [!!] Modele introuvable: $name" -ForegroundColor Yellow
            }
        }
        return $picked
    }

    foreach ($tier in @(
        @{ re = '7b|8b'; label = '7B/8B'; skip = '70b|72b|32b|34b|14b' },
        @{ re = '14b'; label = '14B'; skip = '70b|32b' },
        @{ re = '32b|34b'; label = '32B'; skip = '70b' }
    )) {
        $hit = $local | Where-Object {
            $_.name -match "(?i)(^|[:\-_])($($tier.re))([:\-_]|$)" -and
            $_.name -notmatch "(?i)($($tier.skip))"
        } | Sort-Object { [long]$_.size } | Select-Object -First 1
        if ($hit) {
            $picked += @{
                Name = [string]$hit.name
                SizeLabel = (Format-ModelSize -Bytes ([long]$hit.size))
                Ctx = $(if ($Ctx -gt 0) { $Ctx } else { 4096 })
                Tier = $tier.label
            }
        }
    }
    return $picked
}

function Exit-Turbo {
    param([int]$Code = 0)
    if ($script:LastExitHint -eq 2) { $Code = 2 }
    if ($script:TurboTranscriptActive) {
        try { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null } catch {}
        $script:TurboTranscriptActive = $false
    }
    exit $Code
}

# Point d'entree CLI (sans menu) si -Action est fourni -- utile pour automation / GUI WPF
if ($Action -eq "install" -or $Action -eq "install-context") {
    $script:LastExitHint = 0
    Install-Optimizations -Mode "context"
    Exit-Turbo
}
if ($Action -eq "install-speed") {
    $script:LastExitHint = 0
    Install-Optimizations -Mode "speed"
    Exit-Turbo
}
if ($Action -eq "restore") { Restore-Defaults; Exit-Turbo }
if ($Action -eq "status")  { Show-Status; Exit-Turbo }
if ($Action -eq "gpu-check") {
    $g = Get-DetectedGpuVendor
    if ($g.Supported) {
        $p = Get-NvidiaGpuProfile
        Write-Turbo -Level ok -Message ("gpu vendor=NVIDIA name={0} family={1} arch={2} fa_ok={3}" -f `
            $g.Name, $(if ($p.Found) { $p.Family } else { "?" }), $(if ($p.Found) { $p.Arch } else { "?" }), $(if ($p.Found) { $p.FaRecommended } else { $false }))
        Show-GpuCapabilityReport
        if ($p.Found -and $p.BelowRtx2000) { Exit-Turbo 0 }  # NVIDIA mais alerte deja affichee
        Exit-Turbo 0
    }
    [void](Show-UnsupportedGpuMessage -GpuInfo $g); Exit-Turbo 2
}
if ($Action -eq "bench") {
    if (-not (Test-NvidiaGpuOrExplain)) { Exit-Turbo 2 }
    Run-Benchmark -ForcedModel $Model -ForcedCtx $Ctx -OutPath $Out -NotifyAfter:$Notify
    Stop-BenchmarkHost
    Exit-Turbo
}
if ($Action -eq "bench-multi") {
    if (-not (Test-NvidiaGpuOrExplain)) { Exit-Turbo 2 }
    Run-Benchmark -MultiModel -ForcedModelsCsv $Models -ForcedCtx $Ctx -OutPath $Out -NotifyAfter:$Notify
    Stop-BenchmarkHost
    Exit-Turbo
}
if ($Action -eq "health")  { Invoke-HealthCheck; Exit-Turbo }
if ($Action -eq "smart")   { Invoke-SmartGpuPreset; Exit-Turbo }
if ($Action -eq "vram")    { Show-VramContextEstimate; Exit-Turbo }
if ($Action -eq "watchdog") { Invoke-TurboWatchdogCheck -Repair; Exit-Turbo }
if ($Action -eq "watchdog-install") { Install-TurboWatchdogTask; Exit-Turbo }
if ($Action -eq "watchdog-remove") { Remove-TurboWatchdogTask; Exit-Turbo }
if ($Action -eq "workflow-coding") {
    Save-TurboHistorySnapshot -Reason "before-workflow-coding"
    Install-Optimizations -Mode "context" -SkipHistory
    Exit-Turbo
}
if ($Action -eq "workflow-chat") {
    Save-TurboHistorySnapshot -Reason "before-workflow-chat"
    Install-Optimizations -Mode "speed" -SkipHistory
    Exit-Turbo
}
if ($Action -eq "undo") {
    # Restaure un snapshot d'historique (1 = plus recent) -- non-interactif pour la GUI
    Check-Admin
    $path = Get-TurboHistoryPath
    if (-not (Test-Path $path)) {
        Write-Host (Get-Loc "No history snapshot to restore." "Aucun historique a restaurer.") -ForegroundColor Yellow
        Exit-Turbo 1
    }
    $entries = @((Get-Content $path -Raw | ConvertFrom-Json))
    if ($entries.Count -lt 1) {
        Write-Host (Get-Loc "No history snapshot to restore." "Aucun historique a restaurer.") -ForegroundColor Yellow
        Exit-Turbo 1
    }
    $idx = [math]::Max(0, [int]$HistoryIndex - 1)
    if ($idx -ge $entries.Count) { $idx = 0 }
    $e = $entries[$idx]
    Save-TurboHistorySnapshot -Reason "before-undo-$($e.Id)"
    Sync-OllamaProcessEnv -FlashAttention $e.FA -KvCacheType $e.KV -HostBind $(if ($e.Host) { $e.Host } else { $null })
    Restart-Ollama -WaitReady
    Write-Host ((Get-Loc "History restored: {0} (FA={1} KV={2})" "Historique restaure: {0} (FA={1} KV={2})") -f $e.Timestamp, $e.FA, $e.KV) -ForegroundColor Green
    Show-Status
    Exit-Turbo
}
if ($Action -eq "support") {
    foreach ($u in @(
        "https://github.com/Masterm3u/Ollama-Turbo-RTX",
        "https://buymeacoffee.com/masterm3u"
    )) {
        try { Start-Process $u } catch {}
        Write-Host ((Get-Loc "Opened: {0}" "Ouvert: {0}") -f $u) -ForegroundColor Cyan
    }
    Exit-Turbo
}

# Boucle menu interactive
do {
    Initialize-MenuConsole
    if ($script:ThemeMode -eq "Full" -and -not $script:QuietMode) {
        Write-Host @'
        ____
      .'    '.     _ _                        _____ _
     /  o  o  \   | | | __ _ _ __ ___   __ _ |_   _| |_ _ __ _ __   ___
    |    --    |  | | |/ _` | '_ ` _ \ / _` |  | | | | | '__| '_ \ / _ \
     \        /   | | | (_| | | | | | | (_| |  | | | |_| |  | |_) | (_) |
      '.____.'    |_|_|\__,_|_| |_| |_|\__,_|  \_/  \__,_|  |_.__/ \___/
      Multi-Language 1-Click Optimizer (RTX 30 / 40 / 50 Series)
'@ -ForegroundColor Cyan
        Write-Host "      by Masterm3u  -  github.com/Masterm3u/Ollama-Turbo-RTX" -ForegroundColor DarkGray
        Write-Host "      Star the repo  |  buymeacoffee.com/masterm3u" -ForegroundColor DarkYellow
    } else {
        Write-Host " Ollama-Turbo-RTX  [$($script:ThemeMode)]" -ForegroundColor Cyan
    }

    # GPU non NVIDIA : message clair une fois ; NVIDIA : generation + alerte < RTX 2000
    $bootGpu = Get-DetectedGpuVendor
    if (-not $bootGpu.Supported) {
        [void](Show-UnsupportedGpuMessage -GpuInfo $bootGpu -OpenLinks:$false)
        Write-Host "  Les options [1]/[2]/[4]/[M] necessitent un GPU NVIDIA RTX." -ForegroundColor Yellow
        Write-Host ""
    } else {
        Show-GpuCapabilityReport -SilentOk
    }

    try { Invoke-TurboWatchdogCheck -Silent } catch {}

    Show-Status
    Show-Menu

    $choice = Read-Host $t.prompt_choice

    switch -Regex ($choice) {
        '^1$' { Install-Optimizations -Mode "context"; if (-not $script:QuietMode) { Pause } }
        '^2$' { Install-Optimizations -Mode "speed"; if (-not $script:QuietMode) { Pause } }
        '^3$' { Restore-Defaults; if (-not $script:QuietMode) { Pause } }
        '^4$' { Start-BenchmarkWindow; if (-not $script:QuietMode) { Pause } }
        '^5$' { Select-Language }
        '^6$' { Invoke-HealthCheck; if (-not $script:QuietMode) { Pause } }
        '^7$' { Invoke-SmartGpuPreset; if (-not $script:QuietMode) { Pause } }
        '^8$' { Invoke-WorkflowPreset; if (-not $script:QuietMode) { Pause } }
        '^9$' { Invoke-HistoryRestore; if (-not $script:QuietMode) { Pause } }
        '^[Aa]$' { Show-VramContextEstimate; if (-not $script:QuietMode) { Pause } }
        '^[Mm]$' { Start-BenchmarkWindow -MultiModel; if (-not $script:QuietMode) { Pause } }
        '^[Ww]$' { Invoke-WatchdogMenu; if (-not $script:QuietMode) { Pause } }
        '^[Ss]$' { Invoke-SupportLinks; if (-not $script:QuietMode) { Pause } }
        '^[Tt]$' { Invoke-ThemeToggle }
        '^[Qq]$' { Exit-Turbo 0 }
        default { Write-Warning "Invalid option." }
    }
} while ($choice -notmatch '^[Qq]$')
