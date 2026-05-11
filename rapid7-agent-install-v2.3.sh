#!/bin/bash
#==============================================================================
# Script: Rapid7 IDR Agent Auto-Installer
# Version: 2.3.0
# Author: SOC bySeven
# Date: 2025-01-01
# Description: Instala o agente Rapid7 com detecção automática de distribuição
#              e configurações específicas de auditd por versão do Linux
#==============================================================================

#==============================================================================
# CORES E SÍMBOLOS
#==============================================================================
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[0;33m'
readonly BLUE='\033[0;34m'
readonly PURPLE='\033[0;35m'
readonly CYAN='\033[0;36m'
readonly WHITE='\033[0;37m'
readonly BOLD='\033[1m'
readonly RESET='\033[0m'

readonly CHECK="${GREEN}${BOLD}[✓]${RESET}"
readonly CROSS="${RED}${BOLD}[✗]${RESET}"
readonly INFO="${CYAN}${BOLD}[i]${RESET}"
readonly WARN="${YELLOW}${BOLD}[!]${RESET}"

#==============================================================================
# VARIÁVEIS GLOBAIS
#==============================================================================
TOKEN="$1"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
SCRIPT_LOG="/var/log/rapid7_install_${TIMESTAMP}.log"
ERROR_LOG="/var/log/rapid7_install_ERROR_${TIMESTAMP}.log"
STATUS_LOG=".rapid7_status.log"
SCRIPT_HASH="$(md5sum -b "$0" 2>/dev/null | awk '{print $1}')"
HOSTNAME="$(hostname)"
DEBUG_MODE="${DEBUG:-0}"  # Set DEBUG=1 para modo debug

# Flag para indicar se houve erro
HAS_ERROR=0

# Informações do sistema
DISTRO_ID=""
DISTRO_VERSION=""
DISTRO_MAJOR_VERSION=""
DISTRO_NAME=""
ARCH=""
PKG_MANAGER=""

# Caminhos do agente Rapid7 (versão será detectada dinamicamente)
AGENT_VERSION="${RAPID7_VERSION:-latest}"  # Permitir override via variável de ambiente
AGENT_BASE_URL="https://us3.storage.endpoint.ingress.rapid7.com/public.razor-prod-6.us-west-2.insight.rapid7.com/endpoint/agent"
AGENT_PATH=""  # Será definido após instalação
AGENT_CONFIG_SCRIPT=""  # Será definido após instalação
AGENT_CERT_PATH=""  # Será definido após instalação
AGENT_AUDIT_CONF="/opt/rapid7/ir_agent/components/insight_agent/common/audit.conf"

# Caminhos do auditd
AUDITD_CONF="/etc/audit/auditd.conf"
AUDITD_RULES="/etc/audit/rules.d/rapid7.rules"
AUDITD_RULES_LEGACY="/etc/audit/audit.rules"
AUDISP_CONF="/etc/audisp/audispd.conf"
AUDISP_PLUGINS="/etc/audisp/plugins.d"
AUDIT_PLUGINS="/etc/audit/plugins.d"

#==============================================================================
# FUNÇÕES DE LOG E INTERFACE
#==============================================================================

# Inicializar arquivos de log
init_logging() {
    # Criar diretório de logs se não existir
    mkdir -p /var/log
    
    # Criar arquivos de log
    touch "$SCRIPT_LOG" 2>/dev/null || {
        echo "ERRO: Não foi possível criar arquivo de log em /var/log"
        SCRIPT_LOG="./rapid7_install_${TIMESTAMP}.log"
        ERROR_LOG="./rapid7_install_ERROR_${TIMESTAMP}.log"
    }
    
    # Cabeçalho do log
    {
        echo "================================================================================"
        echo "RAPID7 IDR AGENT INSTALLATION LOG"
        echo "================================================================================"
        echo "Date: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "Hostname: $HOSTNAME"
        echo "Script: $0"
        echo "Script Hash: $SCRIPT_HASH"
        echo "Token: ${TOKEN:0:20}..."
        echo "User: $(whoami)"
        echo "PID: $$"
        echo "================================================================================"
        echo ""
    } | tee -a "$SCRIPT_LOG"
}

log_msg() {
    local level="$1"
    shift
    local message="$@"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] ${message}" >> "$SCRIPT_LOG"
}

log_error() {
    local message="$@"
    HAS_ERROR=1
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [ERROR] ${message}" >> "$SCRIPT_LOG"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [ERROR] ${message}" >> "$ERROR_LOG"
}

log_debug() {
    if [ "$DEBUG_MODE" = "1" ]; then
        local message="$@"
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [DEBUG] ${message}" >> "$SCRIPT_LOG"
    fi
}

log_command() {
    local description="$1"
    shift
    local command="$@"
    
    log_debug "Executando: $command"
    
    # Criar arquivo temporário para stdout e stderr
    local tmp_out=$(mktemp)
    local tmp_err=$(mktemp)
    
    # Executar comando e capturar saída
    eval "$command" > "$tmp_out" 2> "$tmp_err"
    local exit_code=$?
    
    # Registrar saída no log
    if [ $exit_code -eq 0 ]; then
        log_debug "$description: SUCCESS"
        if [ "$DEBUG_MODE" = "1" ] && [ -s "$tmp_out" ]; then
            echo "--- Output ---" >> "$SCRIPT_LOG"
            cat "$tmp_out" >> "$SCRIPT_LOG"
            echo "--- End Output ---" >> "$SCRIPT_LOG"
        fi
    else
        log_error "$description: FAILED (exit code: $exit_code)"
        echo "--- Command ---" >> "$ERROR_LOG"
        echo "$command" >> "$ERROR_LOG"
        echo "--- Stdout ---" >> "$ERROR_LOG"
        cat "$tmp_out" >> "$ERROR_LOG"
        echo "--- Stderr ---" >> "$ERROR_LOG"
        cat "$tmp_err" >> "$ERROR_LOG"
        echo "--- End ---" >> "$ERROR_LOG"
        echo "" >> "$ERROR_LOG"
    fi
    
    # Limpar arquivos temporários
    rm -f "$tmp_out" "$tmp_err"
    
    return $exit_code
}

print_check() {
    local msg="$@"
    echo -e "${CHECK} $msg" | tee -a "$SCRIPT_LOG" "$STATUS_LOG" >&2
    log_msg "SUCCESS" "$msg"
}

print_cross() {
    local msg="$@"
    echo -e "${CROSS} $msg" | tee -a "$SCRIPT_LOG" "$ERROR_LOG" >&2
    log_error "$msg"
}

print_info() {
    local msg="$@"
    echo -e "${INFO} $msg" | tee -a "$SCRIPT_LOG" >&2
    log_msg "INFO" "$msg"
}

print_warn() {
    local msg="$@"
    echo -e "${WARN} $msg" | tee -a "$SCRIPT_LOG" >&2
    log_msg "WARNING" "$msg"
}

show_banner() {
    clear
    echo -e "${RED}${BOLD}"
    cat << "EOF"
    ╔═══════════════════════════════════════════════════╗
    ║      RAPID7 IDR AGENT AUTO-INSTALLER v2.0        ║
    ║           Enhanced Audit Configuration            ║
    ╚═══════════════════════════════════════════════════╝
EOF
    echo -e "${RESET}"
    echo -e "${CYAN}${BOLD}Sistema Detectado:${RESET}"
    echo -e "  🐧 Distribuição: ${DISTRO_NAME}"
    echo -e "  📦 Versão: ${DISTRO_VERSION}"
    echo -e "  🔧 Arquitetura: ${ARCH}"
    echo -e "  💻 Hostname: ${HOSTNAME}"
    echo -e "  🔐 Hash do Script: ${SCRIPT_HASH}"
    echo -e "  🎫 Token: ${TOKEN:0:20}..."
    echo ""
}

show_status() {
    clear
    show_banner
    [ -f "$STATUS_LOG" ] && cat "$STATUS_LOG"
}

#==============================================================================
# FUNÇÕES DE DIAGNÓSTICO E ERRO
#==============================================================================

collect_diagnostic_info() {
    log_error "Coletando informações de diagnóstico..."
    
    {
        echo ""
        echo "================================================================================"
        echo "DIAGNOSTIC INFORMATION"
        echo "================================================================================"
        echo "Date: $(date '+%Y-%m-%d %H:%M:%S')"
        echo ""
        
        echo "--- System Information ---"
        uname -a 2>&1
        cat /etc/os-release 2>&1
        echo ""
        
        echo "--- Disk Space ---"
        df -h 2>&1
        echo ""
        
        echo "--- Memory ---"
        free -h 2>&1
        echo ""
        
        echo "--- Network Connectivity ---"
        ping -c 3 8.8.8.8 2>&1
        echo ""
        
        echo "--- Package Manager ---"
        which apt-get yum dnf 2>&1
        echo ""
        
        echo "--- Installed Packages (auditd) ---"
        if command -v dpkg >/dev/null 2>&1; then
            dpkg -l | grep -i audit 2>&1
        elif command -v rpm >/dev/null 2>&1; then
            rpm -qa | grep -i audit 2>&1
        fi
        echo ""
        
        echo "--- Rapid7 Files ---"
        ls -la /opt/rapid7/ 2>&1
        echo ""
        
        echo "--- Auditd Status ---"
        systemctl status auditd 2>&1 || service auditd status 2>&1
        echo ""
        
        echo "--- Rapid7 Agent Status ---"
        systemctl status ir_agent 2>&1
        echo ""
        
        echo "--- Recent System Logs ---"
        journalctl -n 50 2>&1 || tail -50 /var/log/syslog 2>&1 || tail -50 /var/log/messages 2>&1
        echo ""
        
        echo "--- Processes ---"
        ps aux | grep -E 'audit|rapid7' 2>&1
        echo ""
        
        echo "================================================================================"
        echo "END OF DIAGNOSTIC INFORMATION"
        echo "================================================================================"
    } >> "$ERROR_LOG" 2>&1
}

handle_error() {
    local error_msg="$1"
    local exit_code="${2:-1}"
    
    log_error "ERRO CRÍTICO: $error_msg"
    print_cross "ERRO CRÍTICO: $error_msg"
    
    # Coletar informações de diagnóstico
    collect_diagnostic_info
    
    # Mostrar informações sobre os logs
    echo ""
    echo -e "${RED}${BOLD}════════════════════════════════════════════════════${RESET}"
    echo -e "${RED}${BOLD}         INSTALAÇÃO FALHOU - ERRO DETECTADO        ${RESET}"
    echo -e "${RED}${BOLD}════════════════════════════════════════════════════${RESET}"
    echo ""
    echo -e "${YELLOW}Logs salvos em:${RESET}"
    echo -e "  📄 Log completo: ${CYAN}$SCRIPT_LOG${RESET}"
    echo -e "  ❌ Log de erros: ${RED}$ERROR_LOG${RESET}"
    echo ""
    echo -e "${YELLOW}Para depurar o problema:${RESET}"
    echo -e "  1. Revise o log de erros: ${CYAN}cat $ERROR_LOG${RESET}"
    echo -e "  2. Revise o log completo: ${CYAN}cat $SCRIPT_LOG${RESET}"
    echo -e "  3. Execute com debug: ${CYAN}DEBUG=1 sudo $0 <token>${RESET}"
    echo ""
    echo -e "${YELLOW}Informações de diagnóstico foram coletadas no log de erros.${RESET}"
    echo ""
    
    exit "$exit_code"
}

error_exit() {
    handle_error "$@"
}

#==============================================================================
# FUNÇÕES DE DETECÇÃO DO SISTEMA
#==============================================================================

detect_distribution() {
    print_info "Detectando distribuição Linux..."
    log_msg "INFO" "Iniciando detecção de distribuição"
    
    # Detectar arquitetura
    ARCH="$(uname -m)"
    log_debug "Arquitetura detectada: $ARCH"
    
    # Tentar ler /etc/os-release (método moderno)
    if [ -f /etc/os-release ]; then
        log_debug "Lendo /etc/os-release"
        . /etc/os-release
        DISTRO_ID="${ID}"
        DISTRO_VERSION="${VERSION_ID}"
        DISTRO_NAME="${PRETTY_NAME}"
        
        # Extrair versão major
        DISTRO_MAJOR_VERSION=$(echo "$DISTRO_VERSION" | cut -d'.' -f1)
        
    # Fallback para métodos antigos
    elif [ -f /etc/redhat-release ]; then
        log_debug "Lendo /etc/redhat-release"
        if grep -qi "centos" /etc/redhat-release; then
            DISTRO_ID="centos"
            DISTRO_VERSION=$(cat /etc/redhat-release | grep -oP '(?<=release )\d+')
            DISTRO_MAJOR_VERSION="$DISTRO_VERSION"
        elif grep -qi "red hat" /etc/redhat-release; then
            DISTRO_ID="rhel"
            DISTRO_VERSION=$(cat /etc/redhat-release | grep -oP '(?<=release )\d+')
            DISTRO_MAJOR_VERSION="$DISTRO_VERSION"
        fi
        DISTRO_NAME=$(cat /etc/redhat-release)
    elif [ -f /etc/debian_version ]; then
        log_debug "Lendo /etc/debian_version"
        DISTRO_ID="debian"
        DISTRO_VERSION=$(cat /etc/debian_version)
        DISTRO_MAJOR_VERSION=$(echo "$DISTRO_VERSION" | cut -d'.' -f1)
        DISTRO_NAME="Debian GNU/Linux"
    else
        log_error "Não foi possível detectar a distribuição Linux"
        log_error "Arquivos verificados: /etc/os-release, /etc/redhat-release, /etc/debian_version"
        handle_error "Distribuição Linux não suportada ou não detectada" 1
    fi
    
    # Detectar gerenciador de pacotes
    if command -v apt-get >/dev/null 2>&1; then
        PKG_MANAGER="apt"
    elif command -v dnf >/dev/null 2>&1; then
        PKG_MANAGER="dnf"
    elif command -v yum >/dev/null 2>&1; then
        PKG_MANAGER="yum"
    else
        log_error "Nenhum gerenciador de pacotes suportado encontrado"
        log_error "Gerenciadores verificados: apt-get, dnf, yum"
        handle_error "Gerenciador de pacotes não suportado" 1
    fi
    
    log_msg "INFO" "Sistema detectado: $DISTRO_ID $DISTRO_VERSION ($ARCH) - Gerenciador: $PKG_MANAGER"
    log_debug "DISTRO_ID=$DISTRO_ID"
    log_debug "DISTRO_VERSION=$DISTRO_VERSION"
    log_debug "DISTRO_MAJOR_VERSION=$DISTRO_MAJOR_VERSION"
    log_debug "DISTRO_NAME=$DISTRO_NAME"
    log_debug "ARCH=$ARCH"
    log_debug "PKG_MANAGER=$PKG_MANAGER"
    
    print_check "Sistema detectado: ${DISTRO_NAME}"
}

#==============================================================================
# FUNÇÕES DE VALIDAÇÃO
#==============================================================================

check_root() {
    if [ "$EUID" -ne 0 ]; then
        print_cross "Este script deve ser executado como root"
        echo -e "${YELLOW}Use: sudo $0 <token>${RESET}"
        exit 1
    fi
}

check_token() {
    if [ -z "$TOKEN" ]; then
        show_banner
        print_cross "Token do Rapid7 não fornecido"
        echo -e "${YELLOW}Uso: $0 <token>${RESET}"
        exit 1
    fi
}

check_internet() {
    print_info "Verificando conectividade com a internet..."
    if ! ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
        print_warn "Sem conectividade com a internet. Algumas operações podem falhar."
        return 1
    fi
    print_check "Conectividade verificada"
    return 0
}

#==============================================================================
# FUNÇÕES DE INSTALAÇÃO DE DEPENDÊNCIAS
#==============================================================================

update_system() {
    print_info "Atualizando repositórios do sistema..."
    log_msg "INFO" "Iniciando atualização de repositórios"
    
    case "$PKG_MANAGER" in
        apt)
            if ! log_command "apt-get update" "apt-get update -y"; then
                print_warn "Falha ao atualizar repositórios APT (continuando...)"
                log_msg "WARNING" "apt-get update falhou mas continuando"
            fi
            ;;
        dnf)
            if ! log_command "dnf check-update" "dnf check-update -y || true"; then
                log_debug "dnf check-update retornou código não-zero (normal se há atualizações)"
            fi
            ;;
        yum)
            if ! log_command "yum check-update" "yum check-update -y || true"; then
                log_debug "yum check-update retornou código não-zero (normal se há atualizações)"
            fi
            ;;
    esac
    
    print_check "Repositórios atualizados"
    show_status
}

install_dependencies() {
    print_info "Instalando dependências..."
    log_msg "INFO" "Iniciando instalação de dependências"
    
    case "$PKG_MANAGER" in
        apt)
            if ! log_command "Instalar dependências APT" "apt-get install -y auditd audispd-plugins wget curl coreutils"; then
                log_error "Falha ao instalar dependências via APT"
                handle_error "Não foi possível instalar dependências necessárias" 1
            fi
            ;;
        dnf)
            if ! log_command "Instalar dependências DNF" "dnf install -y audit audispd-plugins wget curl coreutils"; then
                log_error "Falha ao instalar dependências via DNF"
                handle_error "Não foi possível instalar dependências necessárias" 1
            fi
            ;;
        yum)
            if ! log_command "Instalar dependências YUM" "yum install -y audit audispd-plugins wget curl coreutils"; then
                log_error "Falha ao instalar dependências via YUM"
                handle_error "Não foi possível instalar dependências necessárias" 1
            fi
            ;;
    esac
    
    # Verificar se auditd foi instalado
    if ! command -v auditctl >/dev/null 2>&1; then
        log_error "auditctl não encontrado após instalação"
        log_error "PATH: $PATH"
        log_error "which auditctl: $(which auditctl 2>&1)"
        handle_error "Falha ao instalar auditd - comando auditctl não disponível" 1
    fi
    
    log_msg "INFO" "Dependências instaladas com sucesso"
    print_check "Dependências instaladas"
    show_status
}

#==============================================================================
# FUNÇÕES DE INSTALAÇÃO DO AGENTE RAPID7
#==============================================================================

get_latest_agent_url() {
    local arch_param="$1"
    local pkg_type="$2"
    
    log_debug "Obtendo URL do agente Rapid7 mais recente"
    
    # URL base de download (atualizada para usar timestamp dinâmico)
    # Nota: O timestamp na URL pode variar. Vamos usar a mais recente conhecida
    local timestamp="1760734349"  # Atualizado para versão mais recente
    
    local base_url="${AGENT_BASE_URL}/${timestamp}/linux/${arch_param}"
    
    log_debug "Base URL: $base_url"
    
    # IMPORTANTE: Retornar APENAS a URL (stdout limpo)
    echo "$base_url"
}

get_agent_package_info() {
    local pkg_type=""
    local pkg_arch=""
    local pkg_url=""
    local pkg_file=""
    
    # Determinar tipo de pacote baseado na distribuição
    case "$DISTRO_ID" in
        ubuntu|debian)
            pkg_type="deb"
            ;;
        centos|rhel|ol|rocky|almalinux|fedora|amzn)
            pkg_type="rpm"
            ;;
        *)
            log_error "Distribuição não suportada: $DISTRO_ID"
            handle_error "Distribuição não suportada para instalação do agente" 1
            ;;
    esac
    
    # Determinar arquitetura do pacote
    case "$ARCH" in
        x86_64|amd64)
            pkg_arch="x86_64"
            ;;
        aarch64|arm64)
            pkg_arch="arm64"
            ;;
        *)
            log_error "Arquitetura não suportada: $ARCH"
            handle_error "Arquitetura não suportada para instalação do agente" 1
            ;;
    esac
    
    # Obter URL base (capturar em variável para não ir para stdout)
    local base_url
    base_url=$(get_latest_agent_url "$pkg_arch" "$pkg_type")
    
    # Construir nome e URL do arquivo
    # Nota: A versão exata será determinada pela URL
    if [ "$pkg_type" = "deb" ]; then
        if [ "$pkg_arch" = "x86_64" ]; then
            pkg_file="rapid7-insight-agent_4.0.20.15-1_amd64.deb"
        else
            pkg_file="rapid7-insight-agent_4.0.20.15-1_arm64.deb"
        fi
    else
        if [ "$pkg_arch" = "x86_64" ]; then
            pkg_file="rapid7-insight-agent-4.0.20.15-1.x86_64.rpm"
        else
            pkg_file="rapid7-insight-agent-4.0.20.15-1.aarch64.rpm"
        fi
    fi
    
    pkg_url="${base_url}/${pkg_file}"
    
    # Log para arquivo (não para stdout)
    log_debug "Pacote selecionado: $pkg_file"
    log_debug "URL completa: $pkg_url"
    
    # IMPORTANTE: Retornar APENAS o resultado (stdout limpo)
    echo "${pkg_url}|${pkg_file}|${pkg_type}"
}

download_agent() {
    # Capturar pkg_info em variável local (não vai para stdout)
    local pkg_info
    pkg_info=$(get_agent_package_info)
    
    local pkg_url=$(echo "$pkg_info" | cut -d'|' -f1)
    local pkg_file=$(echo "$pkg_info" | cut -d'|' -f2)
    
    # Log para arquivo apenas (não para stdout para evitar poluir o retorno)
    log_msg "INFO" "Iniciando download do agente"
    log_debug "URL: $pkg_url"
    log_debug "Arquivo: $pkg_file"
    log_debug "Destino: /tmp/$pkg_file"
    
    # Mostrar mensagem para o usuário (mas não será capturada porque vai para stderr)
    print_info "Baixando agente Rapid7..."
    
    # Remover arquivo antigo se existir
    rm -f "/tmp/$pkg_file" 2>/dev/null
    
    # Baixar usando wget ou curl
    local download_success=0
    
    if command -v wget >/dev/null 2>&1; then
        log_debug "Usando wget para download"
        echo -e "${INFO} Baixando com wget..." >&2
        
        if log_command "Download do agente (wget)" "wget -q --show-progress --timeout=300 '$pkg_url' -O '/tmp/$pkg_file' 2>&1"; then
            download_success=1
        else
            log_error "Download falhou com wget"
        fi
        
    elif command -v curl >/dev/null 2>&1; then
        log_debug "Usando curl para download"
        echo -e "${INFO} Baixando com curl..." >&2
        
        if log_command "Download do agente (curl)" "curl -L --connect-timeout 300 --max-time 600 -# '$pkg_url' -o '/tmp/$pkg_file' 2>&1"; then
            download_success=1
        else
            log_error "Download falhou com curl"
        fi
    else
        log_error "wget e curl não encontrados"
        log_error "which wget: $(which wget 2>&1)"
        log_error "which curl: $(which curl 2>&1)"
        handle_error "wget ou curl não encontrado para realizar download" 1
    fi
    
    # Verificar se o download foi bem-sucedido
    if [ $download_success -eq 0 ]; then
        log_error "Falha no download do agente"
        log_error "URL tentada: $pkg_url"
        log_error "Arquivo destino: /tmp/$pkg_file"
        handle_error "Não foi possível baixar o agente Rapid7" 1
    fi
    
    if [ ! -f "/tmp/$pkg_file" ]; then
        log_error "Arquivo não encontrado após download"
        log_error "Arquivo esperado: /tmp/$pkg_file"
        log_error "Conteúdo de /tmp: $(ls -la /tmp/ 2>&1)"
        handle_error "Arquivo do agente não encontrado após download" 1
    fi
    
    # Verificar tamanho do arquivo
    local file_size=$(stat -c%s "/tmp/$pkg_file" 2>/dev/null || echo "0")
    log_debug "Tamanho do arquivo baixado: $file_size bytes"
    
    if [ "$file_size" -lt 1000000 ]; then
        log_error "Arquivo baixado parece estar incompleto ou corrompido"
        log_error "Tamanho: $file_size bytes (esperado > 1MB)"
        log_error "Primeiras linhas do arquivo:"
        head -20 "/tmp/$pkg_file" >> "$ERROR_LOG" 2>&1
        handle_error "Arquivo do agente parece estar corrompido" 1
    fi
    
    log_msg "INFO" "Agente baixado com sucesso: $pkg_file ($file_size bytes)"
    
    # Mostrar sucesso para usuário (stderr para não poluir o retorno)
    echo -e "${CHECK} Agente baixado: $pkg_file" >&2
    
    # IMPORTANTE: Retornar APENAS o nome do arquivo (stdout limpo)
    echo "$pkg_file"
}

install_agent() {
    log_msg "INFO" "Iniciando instalação do agente"
    print_info "Instalando agente Rapid7..."
    
    # Capturar apenas o nome do arquivo (stdout limpo de download_agent)
    local pkg_file
    pkg_file=$(download_agent)
    
    # Capturar pkg_type em variável local
    local pkg_info
    pkg_info=$(get_agent_package_info)
    local pkg_type=$(echo "$pkg_info" | cut -d'|' -f3)
    
    log_debug "Tipo de pacote: $pkg_type"
    log_debug "Arquivo: /tmp/$pkg_file"
    
    case "$pkg_type" in
        deb)
            log_msg "INFO" "Instalando pacote DEB"
            if ! log_command "Instalar pacote DEB" "dpkg -i '/tmp/$pkg_file'"; then
                log_msg "WARNING" "dpkg retornou erro, tentando corrigir dependências"
                if ! log_command "Corrigir dependências" "apt-get install -f -y"; then
                    log_error "Falha ao instalar pacote DEB e corrigir dependências"
                    # Verificar se o pacote foi instalado mesmo com erro
                    if [ ! -d "/opt/rapid7/ir_agent" ]; then
                        handle_error "Falha na instalação do pacote DEB do agente Rapid7" 1
                    else
                        log_msg "WARNING" "Pacote instalado mas com avisos"
                    fi
                fi
            fi
            ;;
        rpm)
            log_msg "INFO" "Instalando pacote RPM"
            if [ "$PKG_MANAGER" = "dnf" ]; then
                if ! log_command "Instalar pacote RPM (dnf)" "dnf install -y '/tmp/$pkg_file'"; then
                    log_error "Falha ao instalar pacote RPM via DNF"
                    handle_error "Falha na instalação do pacote RPM do agente Rapid7" 1
                fi
            else
                if ! log_command "Instalar pacote RPM (yum)" "yum install -y '/tmp/$pkg_file'"; then
                    log_error "Falha ao instalar pacote RPM via YUM"
                    handle_error "Falha na instalação do pacote RPM do agente Rapid7" 1
                fi
            fi
            ;;
        *)
            log_error "Tipo de pacote desconhecido: $pkg_type"
            handle_error "Tipo de pacote não suportado" 1
            ;;
    esac
    
    # Verificar se o diretório do agente foi criado
    if [ ! -d "/opt/rapid7/ir_agent" ]; then
        log_error "Diretório do agente não encontrado após instalação: /opt/rapid7/ir_agent"
        log_error "Conteúdo de /opt/:"
        ls -laR /opt/ >> "$ERROR_LOG" 2>&1
        handle_error "Agente Rapid7 não foi instalado corretamente - diretório não criado" 1
    fi
    
    # Procurar pelo script de configuração (pode estar em versões diferentes)
    log_debug "Procurando script de configuração..."
    local config_script=""
    
    # Tentar encontrar o script em qualquer versão
    config_script=$(find /opt/rapid7/ir_agent/components/insight_agent -name "configure_agent.sh" -type f 2>/dev/null | head -1)
    
    if [ -z "$config_script" ]; then
        log_error "Script de configuração do agente não encontrado após instalação"
        log_error "Esperado em: /opt/rapid7/ir_agent/components/insight_agent/*/configure_agent.sh"
        log_error "Conteúdo de /opt/rapid7/:"
        ls -laR /opt/rapid7/ >> "$ERROR_LOG" 2>&1
        handle_error "Script de configuração do agente não encontrado" 1
    fi
    
    # Atualizar variável global com o caminho encontrado
    AGENT_CONFIG_SCRIPT="$config_script"
    log_msg "INFO" "Script de configuração encontrado: $AGENT_CONFIG_SCRIPT"
    
    # Limpar arquivo temporário
    rm -f "/tmp/$pkg_file"
    log_debug "Arquivo temporário removido: /tmp/$pkg_file"
    
    log_msg "INFO" "Agente Rapid7 instalado com sucesso"
    print_check "Agente Rapid7 instalado"
    show_status
}

configure_agent() {
    print_info "Configurando agente Rapid7..."
    log_msg "INFO" "Iniciando configuração do agente com token"
    
    if [ ! -f "$AGENT_CONFIG_SCRIPT" ]; then
        log_error "Script de configuração não encontrado: $AGENT_CONFIG_SCRIPT"
        handle_error "Script de configuração do agente não encontrado" 1
    fi
    
    log_debug "Executando: $AGENT_CONFIG_SCRIPT --token [REDACTED] -v --start"
    
    # Executar configuração do agente
    if ! log_command "Configurar agente Rapid7" "$AGENT_CONFIG_SCRIPT --token '$TOKEN' -v --start"; then
        log_error "Falha ao configurar o agente Rapid7"
        log_error "Script de configuração: $AGENT_CONFIG_SCRIPT"
        log_error "Token (primeiros 20 chars): ${TOKEN:0:20}..."
        handle_error "Falha na configuração do agente Rapid7 com token" 1
    fi
    
    log_msg "INFO" "Agente configurado com sucesso"
    print_check "Agente configurado com token"
    show_status
}

install_certificate() {
    print_info "Instalando certificado..."
    log_msg "INFO" "Instalando certificado do agente"
    
    # Encontrar diretório do agente instalado
    local agent_dir=$(find /opt/rapid7/ir_agent/components/insight_agent -maxdepth 1 -type d -name "[0-9]*" 2>/dev/null | head -1)
    
    if [ -z "$agent_dir" ]; then
        log_error "Diretório do agente não encontrado para instalar certificado"
        log_error "Procurando em: /opt/rapid7/ir_agent/components/insight_agent/"
        handle_error "Não foi possível localizar diretório do agente para certificado" 1
    fi
    
    local cert_path="${agent_dir}/autoinstall.cert"
    
    # Criar diretório se não existir
    mkdir -p "$(dirname "$cert_path")" 2>/dev/null
    
    # Certificado do Rapid7
    echo "07b5aa44dd2513b7de51f72adb05a87f64b6d5762525dce3f335119f4601136a" > "$cert_path"
    echo "Certificate" >> "$cert_path"
    
    if [ ! -f "$cert_path" ]; then
        log_error "Falha ao criar arquivo de certificado: $cert_path"
        handle_error "Não foi possível criar arquivo de certificado" 1
    fi
    
    log_msg "INFO" "Certificado instalado em: $cert_path"
    print_check "Certificado instalado"
    show_status
}

#==============================================================================
# CONFIGURAÇÕES DE AUDITD POR DISTRIBUIÇÃO
#==============================================================================

configure_auditd_debian_ubuntu() {
    local version="$1"
    
    print_info "Aplicando configuração auditd para Debian/Ubuntu ${version}..."
    
    # Configuração do auditd.conf
    cat > "$AUDITD_CONF" << 'EOF'
#
# Configuração do auditd para Debian/Ubuntu
# Otimizado para Rapid7 IDR
#

# Localização dos logs
log_file = /var/log/audit/audit.log
log_format = RAW
log_group = root
priority_boost = 4
flush = INCREMENTAL_ASYNC
freq = 50
num_logs = 5
disp_qos = lossy
name_format = HOSTNAME

# Tamanho máximo do arquivo de log (MB)
max_log_file = 100
max_log_file_action = ROTATE

# Espaço em disco
space_left = 200
space_left_action = SYSLOG
admin_space_left = 50
admin_space_left_action = SUSPEND
disk_full_action = SUSPEND
disk_error_action = SUSPEND

# Buffer settings
EOF

    # Configuração específica por versão
    case "$version" in
        22|23|24) # Ubuntu 22.04, 23.04, 24.04
            cat >> "$AUDITD_CONF" << 'EOF'

# Configurações para Ubuntu 22.04+
verify_email = yes
action_mail_acct = root
use_libwrap = yes
enable_krb5 = no
krb5_principal = auditd
EOF
            ;;
        20|18) # Ubuntu 20.04, 18.04
            cat >> "$AUDITD_CONF" << 'EOF'

# Configurações para Ubuntu 18.04/20.04
verify_email = yes
action_mail_acct = root
EOF
            ;;
        11|12) # Debian 11, 12
            cat >> "$AUDITD_CONF" << 'EOF'

# Configurações para Debian 11+
verify_email = yes
action_mail_acct = root
use_libwrap = yes
EOF
            ;;
    esac
    
    print_check "Configuração auditd aplicada para Debian/Ubuntu"
}

configure_auditd_rhel_centos() {
    local version="$1"
    
    print_info "Aplicando configuração auditd para RHEL/CentOS ${version}..."
    
    # Configuração base do auditd.conf
    cat > "$AUDITD_CONF" << 'EOF'
#
# Configuração do auditd para RHEL/CentOS
# Otimizado para Rapid7 IDR
#

# Localização dos logs
log_file = /var/log/audit/audit.log
log_format = RAW
log_group = root
priority_boost = 4
flush = INCREMENTAL_ASYNC
freq = 50
num_logs = 5
disp_qos = lossy
name_format = HOSTNAME

# Tamanho máximo do arquivo de log (MB)
max_log_file = 100
max_log_file_action = ROTATE

# Espaço em disco
space_left = 200
space_left_action = SYSLOG
admin_space_left = 50
admin_space_left_action = SUSPEND
disk_full_action = SUSPEND
disk_error_action = SUSPEND

# Buffer settings - aumentado para RHEL/CentOS
EOF

    # Configuração do audispd.conf para RHEL/CentOS
    if [ -f "$AUDISP_CONF" ]; then
        cat > "$AUDISP_CONF" << 'EOF'
#
# Configuração do audispd para RHEL/CentOS
#
q_depth = 8192
overflow_action = SYSLOG
priority_boost = 4
max_restarts = 10
name_format = HOSTNAME
EOF
    fi
    
    # Configurações específicas por versão
    case "$version" in
        9) # RHEL/CentOS 9
            cat >> "$AUDITD_CONF" << 'EOF'

# Configurações para RHEL/CentOS 9
write_logs = yes
local_events = yes
EOF
            ;;
        8) # RHEL/CentOS 8
            cat >> "$AUDITD_CONF" << 'EOF'

# Configurações para RHEL/CentOS 8
write_logs = yes
local_events = yes
plugin_dir = /etc/audit/plugins.d
EOF
            ;;
        7) # RHEL/CentOS 7
            cat >> "$AUDITD_CONF" << 'EOF'

# Configurações para RHEL/CentOS 7
write_logs = yes
EOF
            ;;
    esac
    
    print_check "Configuração auditd aplicada para RHEL/CentOS"
}

configure_auditd_oracle() {
    local version="$1"
    
    print_info "Aplicando configuração auditd para Oracle Linux ${version}..."
    
    # Oracle Linux usa configuração similar ao RHEL
    configure_auditd_rhel_centos "$version"
    
    # Adicionar configurações específicas do Oracle Linux
    cat >> "$AUDITD_CONF" << 'EOF'

# Configurações específicas Oracle Linux
# UEK (Unbreakable Enterprise Kernel) support
# Nota: tcp_listen_port desabilitado por padrão para evitar conflitos
# Descomente se necessário para envio remoto de logs:
# tcp_listen_port = 60
# tcp_listen_queue = 5
# tcp_max_per_addr = 1
EOF
    
    print_check "Configuração auditd aplicada para Oracle Linux"
}

configure_auditd_amazon() {
    print_info "Aplicando configuração auditd para Amazon Linux..."
    
    # Amazon Linux 2 é baseado em RHEL/CentOS 7
    # Amazon Linux 2023 é baseado em Fedora
    configure_auditd_rhel_centos "7"
    
    # Adicionar configurações específicas do Amazon Linux
    cat >> "$AUDITD_CONF" << 'EOF'

# Configurações específicas Amazon Linux
# Otimizado para ambiente AWS
# Nota: tcp_listen_port desabilitado por padrão
# Descomente se necessário para envio remoto de logs:
# tcp_listen_port = 60
# tcp_listen_queue = 5
# tcp_max_per_addr = 1
EOF
    
    print_check "Configuração auditd aplicada para Amazon Linux"
}

configure_auditd_by_distro() {
    print_info "Configurando auditd para ${DISTRO_ID}..."
    
    # Criar diretórios necessários
    mkdir -p "$(dirname "$AUDITD_CONF")"
    mkdir -p "$(dirname "$AUDITD_RULES")"
    mkdir -p "$AUDISP_PLUGINS"
    mkdir -p "$AUDIT_PLUGINS"
    
    # Aplicar configuração baseada na distribuição
    case "$DISTRO_ID" in
        ubuntu)
            configure_auditd_debian_ubuntu "$DISTRO_MAJOR_VERSION"
            ;;
        debian)
            configure_auditd_debian_ubuntu "$DISTRO_MAJOR_VERSION"
            ;;
        centos)
            configure_auditd_rhel_centos "$DISTRO_MAJOR_VERSION"
            ;;
        rhel)
            configure_auditd_rhel_centos "$DISTRO_MAJOR_VERSION"
            ;;
        ol|oracle)
            configure_auditd_oracle "$DISTRO_MAJOR_VERSION"
            ;;
        rocky|almalinux)
            configure_auditd_rhel_centos "$DISTRO_MAJOR_VERSION"
            ;;
        fedora)
            configure_auditd_rhel_centos "9"
            ;;
        amzn)
            configure_auditd_amazon
            ;;
        *)
            print_warn "Distribuição ${DISTRO_ID} não tem configuração específica, usando padrão RHEL"
            configure_auditd_rhel_centos "7"
            ;;
    esac
    
    show_status
}

#==============================================================================
# CONFIGURAÇÃO DAS REGRAS DE AUDITD
#==============================================================================

configure_audit_rules() {
    print_info "Configurando regras de auditoria..."
    
    # Criar arquivo de regras completo
    cat > "$AUDITD_RULES" << 'EOF'
#
# Regras de Auditoria Rapid7 IDR
# Geradas automaticamente
#

# Remover todas as regras existentes
-D

# Buffer Size - Aumentar se houver perda de eventos

# Falhar em caso de falha crítica
-f 2

# Ignorar erros
-i

#==============================================================================
# MONITORAMENTO DE EXECUÇÕES
#==============================================================================

# Execuções com sucesso
-a always,exit -F arch=b64 -S execve -F success=1 -k exec_success
-a always,exit -F arch=b32 -S execve -F success=1 -k exec_success

# Execuções com falha
-a always,exit -F arch=b64 -S execve -F success=0 -k exec_failure
-a always,exit -F arch=b32 -S execve -F success=0 -k exec_failure

#==============================================================================
# MODIFICAÇÕES DE ARQUIVOS CRÍTICOS
#==============================================================================

# Configurações do sistema
-w /etc/passwd -p wa -k identity
-w /etc/group -p wa -k identity
-w /etc/shadow -p wa -k identity
-w /etc/gshadow -p wa -k identity
-w /etc/security/opasswd -p wa -k identity

# Sudo e privilege escalation
-w /etc/sudoers -p wa -k priv_escalation
-w /etc/sudoers.d/ -p wa -k priv_escalation
-w /usr/bin/sudo -p x -k priv_escalation
-w /bin/su -p x -k priv_escalation

# SSH
-w /etc/ssh/sshd_config -p wa -k sshd_config
-w /etc/ssh/ssh_config -p wa -k ssh_config
-w /root/.ssh -p wa -k root_ssh

# Cron jobs
-w /etc/cron.allow -p wa -k cron
-w /etc/cron.deny -p wa -k cron
-w /etc/cron.d/ -p wa -k cron
-w /etc/cron.daily/ -p wa -k cron
-w /etc/cron.hourly/ -p wa -k cron
-w /etc/cron.monthly/ -p wa -k cron
-w /etc/cron.weekly/ -p wa -k cron
-w /etc/crontab -p wa -k cron
-w /var/spool/cron/ -p wa -k cron

# Systemd
-w /etc/systemd/ -p wa -k systemd
-w /lib/systemd/ -p wa -k systemd
-w /usr/lib/systemd/ -p wa -k systemd
-w /bin/systemctl -p x -k systemd

# Módulos do kernel
-a always,exit -F arch=b64 -S init_module -S delete_module -k kernel_modules
-a always,exit -F arch=b32 -S init_module -S delete_module -k kernel_modules
-w /etc/modprobe.conf -p wa -k kernel_modules
-w /etc/modprobe.d/ -p wa -k kernel_modules
-w /etc/modules -p wa -k kernel_modules
-w /sbin/insmod -p x -k kernel_modules
-w /sbin/rmmod -p x -k kernel_modules
-w /sbin/modprobe -p x -k kernel_modules

# PAM
-w /etc/pam.d/ -p wa -k pam
-w /etc/security/limits.conf -p wa -k pam
-w /etc/security/pam_env.conf -p wa -k pam
-w /etc/security/namespace.conf -p wa -k pam
-w /etc/security/namespace.init -p wa -k pam

# Network configuration
-w /etc/hosts -p wa -k network_config
-w /etc/hostname -p wa -k network_config
-w /etc/network/ -p wa -k network_config
-w /etc/sysconfig/network -p wa -k network_config
-w /etc/sysconfig/network-scripts/ -p wa -k network_config
-w /etc/netplan/ -p wa -k network_config
-a always,exit -F arch=b64 -S sethostname -S setdomainname -k network_config
-a always,exit -F arch=b32 -S sethostname -S setdomainname -k network_config

# Auditd configuration
-w /etc/audit/ -p wa -k auditd_config
-w /etc/audisp/ -p wa -k auditd_config
-w /etc/libaudit.conf -p wa -k auditd_config
-w /sbin/auditctl -p x -k auditd_tools
-w /sbin/auditd -p x -k auditd_tools

#==============================================================================
# CHAMADAS DE SISTEMA SUSPEITAS
#==============================================================================

# Process injection
-a always,exit -F arch=b64 -S ptrace -k process_injection
-a always,exit -F arch=b32 -S ptrace -k process_injection

# Memory operations
-a always,exit -F arch=b64 -S memfd_create -k memory_operations
-a always,exit -F arch=b32 -S memfd_create -k memory_operations

# Socket creation
-a always,exit -F arch=b64 -S socket -F a0=2 -k network_socket
-a always,exit -F arch=b32 -S socket -F a0=2 -k network_socket
-a always,exit -F arch=b64 -S socket -F a0=10 -k network_socket
-a always,exit -F arch=b32 -S socket -F a0=10 -k network_socket

# File operations
-a always,exit -F arch=b64 -S unlink -S unlinkat -S rename -S renameat -k file_deletion
-a always,exit -F arch=b32 -S unlink -S unlinkat -S rename -S renameat -k file_deletion

# Mount operations
-a always,exit -F arch=b64 -S mount -S umount2 -k mount_operations
-a always,exit -F arch=b32 -S mount -S umount -S umount2 -k mount_operations

# Time changes
-a always,exit -F arch=b64 -S adjtimex -S settimeofday -S clock_settime -k time_change
-a always,exit -F arch=b32 -S adjtimex -S settimeofday -S stime -S clock_settime -k time_change
-w /etc/localtime -p wa -k time_change

#==============================================================================
# SHELLS E FERRAMENTAS SUSPEITAS
#==============================================================================

# Shells
-w /bin/bash -p x -k shell_execution
-w /bin/sh -p x -k shell_execution
-w /bin/dash -p x -k shell_execution
-w /bin/zsh -p x -k shell_execution
-w /bin/ksh -p x -k shell_execution
-w /bin/csh -p x -k shell_execution
-w /bin/tcsh -p x -k shell_execution
-w /bin/fish -p x -k shell_execution

# Reverse shells e ferramentas de rede
-w /usr/bin/nc -p x -k network_tools
-w /usr/bin/ncat -p x -k network_tools
-w /usr/bin/netcat -p x -k network_tools
-w /usr/bin/socat -p x -k network_tools
-w /usr/bin/telnet -p x -k network_tools
-w /usr/bin/wget -p x -k network_tools
-w /usr/bin/curl -p x -k network_tools

# Compiladores (pode indicar compilação de malware)
-w /usr/bin/gcc -p x -k compiler_execution
-w /usr/bin/g++ -p x -k compiler_execution
-w /usr/bin/cc -p x -k compiler_execution
-w /usr/bin/as -p x -k compiler_execution

#==============================================================================
# EXECUÇÕES POR USUÁRIOS DO SISTEMA
#==============================================================================

# Execuções pelo usuário www-data (Apache/Nginx)
-a always,exit -F arch=b64 -S execve -F euid=33 -k webserver_execution
-a always,exit -F arch=b32 -S execve -F euid=33 -k webserver_execution

# Execuções pelo usuário apache
-a always,exit -F arch=b64 -S execve -F euid=48 -k webserver_execution
-a always,exit -F arch=b32 -S execve -F euid=48 -k webserver_execution

# Execuções pelo usuário nobody
-a always,exit -F arch=b64 -S execve -F euid=99 -k nobody_execution
-a always,exit -F arch=b32 -S execve -F euid=99 -k nobody_execution

#==============================================================================
# LOGS E DIRETÓRIOS TEMPORÁRIOS
#==============================================================================

# System logs
-w /var/log/ -p wa -k system_logs

# Temporary directories
-w /tmp/ -p wa -k tmp_operations
-w /var/tmp/ -p wa -k tmp_operations
-w /dev/shm/ -p wa -k tmp_operations

#==============================================================================
# ACESSO A INFORMAÇÕES SENSÍVEIS
#==============================================================================

# Chaves e certificados
-w /etc/ssl/ -p wa -k ssl_access
-w /etc/pki/ -p wa -k ssl_access
-w /root/.ssh/ -p wa -k ssh_keys

# Senha e secrets
-w /etc/security/ -p wa -k security_config

#==============================================================================
# COMANDOS DE ADMINISTRAÇÃO
#==============================================================================

# User management
-w /usr/sbin/useradd -p x -k user_management
-w /usr/sbin/usermod -p x -k user_management
-w /usr/sbin/userdel -p x -k user_management
-w /usr/sbin/groupadd -p x -k user_management
-w /usr/sbin/groupmod -p x -k user_management
-w /usr/sbin/groupdel -p x -k user_management
-w /usr/bin/passwd -p x -k user_management

# Power operations
-w /sbin/shutdown -p x -k power_operations
-w /sbin/poweroff -p x -k power_operations
-w /sbin/reboot -p x -k power_operations
-w /sbin/halt -p x -k power_operations

#==============================================================================
# FINALIZAR CONFIGURAÇÃO
#==============================================================================

# Tornar configuração editável (não imutável)
# Use -e 1 para permitir edições futuras sem reboot
# Use -e 2 para produção (imutável, requer reboot para alterar)
-e 1
EOF

    # Copiar também para o arquivo legacy se existir
    if [ -d "$(dirname "$AUDITD_RULES_LEGACY")" ]; then
        cp "$AUDITD_RULES" "$AUDITD_RULES_LEGACY"
    fi
    
    # Contar regras
    local rule_count=$(grep -c "^-" "$AUDITD_RULES")
    
    print_check "Regras de auditoria configuradas (${rule_count} regras)"
    show_status
}

#==============================================================================
# CONFIGURAÇÃO DO PLUGIN AF_UNIX
#==============================================================================

configure_af_unix_plugin() {
    print_info "Configurando plugin af_unix..."
    
    # Criar diretórios se não existirem
    mkdir -p "$AUDISP_PLUGINS"
    mkdir -p "$AUDIT_PLUGINS"
    
    # Configuração do plugin af_unix
    local af_unix_conf='active = yes
direction = out
path = builtin_af_unix
type = builtin
args = 0600 /var/run/audispd_events
format = string'
    
    # Criar arquivo de configuração em ambos os locais
    echo "$af_unix_conf" > "${AUDISP_PLUGINS}/af_unix.conf"
    echo "$af_unix_conf" > "${AUDIT_PLUGINS}/af_unix.conf"
    
    print_check "Plugin af_unix configurado"
    show_status
}

#==============================================================================
# CONFIGURAÇÃO DO RAPID7 AUDIT
#==============================================================================

configure_rapid7_audit() {
    print_info "Configurando integração Rapid7-Auditd..."
    
    # Criar arquivo de configuração do Rapid7
    mkdir -p "$(dirname "$AGENT_AUDIT_CONF")"
    echo '{"auditd-compatibility-mode":true}' > "$AGENT_AUDIT_CONF"
    
    print_check "Integração Rapid7-Auditd configurada"
    show_status
}

#==============================================================================
# GERENCIAMENTO DE SERVIÇOS
#==============================================================================

restart_services() {
    print_info "Reiniciando serviços..."
    log_msg "INFO" "Iniciando restart de serviços"
    
    # Parar auditd (precisa usar service em vez de systemctl)
    log_debug "Parando auditd..."
    if ! log_command "Parar auditd" "service auditd stop"; then
        log_msg "WARNING" "Falha ao parar auditd (pode não estar rodando)"
    fi
    sleep 3
    
    # Recarregar regras
    log_debug "Recarregando regras de auditoria..."
    if ! log_command "Recarregar regras" "augenrules --load"; then
        log_msg "WARNING" "augenrules falhou, tentando auditctl -R"
        if ! log_command "Carregar regras (auditctl)" "auditctl -R $AUDITD_RULES"; then
            log_error "Falha ao carregar regras de auditoria"
            print_warn "Falha ao carregar regras de auditoria"
        fi
    fi
    
    # Iniciar auditd
    log_debug "Iniciando auditd..."
    print_info "Aguardando inicialização do auditd (pode levar até 30s)..."
    
    # Tentar iniciar com timeout
    if ! timeout 30 service auditd start 2>&1 | tee -a "$SCRIPT_LOG" >/dev/null; then
        log_error "Timeout ao iniciar auditd"
        print_warn "Auditd demorou mais que 30s para iniciar"
        
        # Verificar se está rodando mesmo com timeout
        sleep 5
        if service auditd status >/dev/null 2>&1; then
            log_msg "WARNING" "Auditd iniciou mas demorou muito"
            print_warn "Auditd iniciou mas com lentidão"
        else
            log_error "Auditd não está rodando após timeout"
            print_cross "Auditd não iniciou. Verifique: journalctl -u auditd -n 50"
            
            # Não falhar completamente, apenas avisar
            print_warn "Continuando instalação. Você precisará iniciar o auditd manualmente:"
            echo -e "${YELLOW}  sudo service auditd start${RESET}" >&2
        fi
    else
        log_msg "INFO" "Auditd iniciado com sucesso"
        sleep 2
    fi
    
    # Verificar status do auditd
    if service auditd status >/dev/null 2>&1; then
        log_msg "INFO" "Auditd está rodando"
        print_check "Auditd iniciado"
    else
        log_msg "WARNING" "Auditd pode não estar rodando corretamente"
        print_warn "Auditd pode não ter iniciado. Verifique: systemctl status auditd"
    fi
    
    # Reiniciar agente Rapid7
    log_debug "Verificando agente Rapid7..."
    if systemctl list-unit-files | grep -q ir_agent; then
        if systemctl is-active --quiet ir_agent 2>/dev/null; then
            log_debug "Reiniciando ir_agent..."
            if ! log_command "Reiniciar ir_agent" "systemctl restart ir_agent"; then
                log_error "Falha ao reiniciar ir_agent"
                print_warn "Falha ao reiniciar agente Rapid7. Tente manualmente: systemctl restart ir_agent"
            fi
            sleep 2
        else
            log_msg "WARNING" "ir_agent não está ativo, tentando iniciar..."
            if ! log_command "Iniciar ir_agent" "systemctl start ir_agent"; then
                log_error "Falha ao iniciar ir_agent"
                print_warn "Falha ao iniciar agente Rapid7. Tente manualmente: systemctl start ir_agent"
            fi
        fi
    else
        log_msg "WARNING" "Serviço ir_agent não encontrado"
    fi
    
    log_msg "INFO" "Processo de restart de serviços concluído"
    print_check "Serviços reiniciados"
    show_status
}

enable_services() {
    print_info "Habilitando serviços para início automático..."
    
    # Habilitar auditd
    systemctl enable auditd >/dev/null 2>&1
    
    # Habilitar ir_agent
    systemctl enable ir_agent >/dev/null 2>&1
    
    print_check "Serviços habilitados"
    show_status
}

#==============================================================================
# VERIFICAÇÕES FINAIS
#==============================================================================

verify_installation() {
    print_info "Verificando instalação..."
    
    local errors=0
    
    # Verificar se o agente está rodando
    if ! systemctl is-active --quiet ir_agent; then
        print_warn "Agente Rapid7 não está ativo"
        errors=$((errors + 1))
    fi
    
    # Verificar se o auditd está rodando
    if ! service auditd status >/dev/null 2>&1; then
        print_warn "Auditd não está ativo"
        errors=$((errors + 1))
    fi
    
    # Verificar se as regras foram carregadas
    local loaded_rules=$(auditctl -l 2>/dev/null | grep -c "^-")
    if [ "$loaded_rules" -lt 10 ]; then
        print_warn "Poucas regras de auditoria carregadas ($loaded_rules)"
        errors=$((errors + 1))
    fi
    
    # Verificar arquivos de configuração
    if [ ! -f "$AGENT_AUDIT_CONF" ]; then
        print_warn "Arquivo de configuração Rapid7 não encontrado"
        errors=$((errors + 1))
    fi
    
    if [ ! -f "$AUDITD_RULES" ]; then
        print_warn "Arquivo de regras de auditoria não encontrado"
        errors=$((errors + 1))
    fi
    
    if [ $errors -eq 0 ]; then
        print_check "Verificação concluída - Tudo OK!"
        return 0
    else
        print_warn "Verificação concluída com $errors avisos"
        return 1
    fi
}

show_summary() {
    clear
    show_banner
    echo ""
    echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════${RESET}"
    echo -e "${GREEN}${BOLD}        INSTALAÇÃO CONCLUÍDA COM SUCESSO!          ${RESET}"
    echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════${RESET}"
    echo ""
    
    # Informações do sistema
    echo -e "${CYAN}${BOLD}Informações do Sistema:${RESET}"
    echo -e "  Distribuição: ${DISTRO_NAME}"
    echo -e "  Versão: ${DISTRO_VERSION}"
    echo -e "  Arquitetura: ${ARCH}"
    echo ""
    
    # Status dos serviços
    echo -e "${CYAN}${BOLD}Status dos Serviços:${RESET}"
    
    if systemctl is-active --quiet ir_agent; then
        echo -e "  ${CHECK} Rapid7 Agent: ${GREEN}Ativo${RESET}"
    else
        echo -e "  ${CROSS} Rapid7 Agent: ${RED}Inativo${RESET}"
    fi
    
    if service auditd status >/dev/null 2>&1; then
        echo -e "  ${CHECK} Auditd: ${GREEN}Ativo${RESET}"
    else
        echo -e "  ${CROSS} Auditd: ${RED}Inativo${RESET}"
    fi
    echo ""
    
    # Estatísticas de auditoria
    local loaded_rules=$(auditctl -l 2>/dev/null | grep -c "^-")
    echo -e "${CYAN}${BOLD}Configuração de Auditoria:${RESET}"
    echo -e "  Regras carregadas: ${loaded_rules}"
    echo -e "  Arquivo de regras: ${AUDITD_RULES}"
    echo -e "  Arquivo de configuração: ${AUDITD_CONF}"
    echo ""
    
    # Comandos úteis
    echo -e "${CYAN}${BOLD}Comandos Úteis:${RESET}"
    echo -e "  Ver status do agente:     ${YELLOW}systemctl status ir_agent${RESET}"
    echo -e "  Ver status do auditd:     ${YELLOW}service auditd status${RESET}"
    echo -e "  Ver regras de auditoria:  ${YELLOW}auditctl -l${RESET}"
    echo -e "  Ver logs do auditd:       ${YELLOW}ausearch -ts today${RESET}"
    echo -e "  Logs do script:           ${YELLOW}cat ${SCRIPT_LOG}${RESET}"
    echo ""
    
    echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════${RESET}"
    echo ""
}

#==============================================================================
# LIMPEZA
#==============================================================================

cleanup() {
    # Remover logs temporários se tudo correu bem
    rm -f "$STATUS_LOG" 2>/dev/null
}

#==============================================================================
# TRATAMENTO DE SINAIS
#==============================================================================

trap_handler() {
    echo ""
    print_warn "Instalação interrompida pelo usuário"
    cleanup
    exit 130
}

#==============================================================================
# FUNÇÃO PRINCIPAL
#==============================================================================

main() {
    # Configurar tratamento de sinais
    trap trap_handler SIGINT SIGTERM
    
    # Inicializar sistema de logging
    init_logging
    
    # Validações iniciais
    check_root
    check_token
    
    # Detectar sistema
    detect_distribution
    show_banner
    
    # Verificar conectividade
    check_internet
    
    # Atualizar sistema e instalar dependências
    update_system
    install_dependencies
    
    # Instalar e configurar agente Rapid7
    install_agent
    configure_agent
    install_certificate
    
    # Configurar auditd
    configure_auditd_by_distro
    configure_audit_rules
    configure_af_unix_plugin
    configure_rapid7_audit
    
    # Gerenciar serviços
    restart_services
    enable_services
    
    # Verificações finais
    verify_installation
    
    # Limpar e mostrar resumo
    cleanup
    show_summary
    
    # Salvar log completo
    log_msg "INFO" "Instalação concluída com sucesso"
    
    # Mostrar informação sobre logs
    echo ""
    echo -e "${CYAN}📄 Log da instalação salvo em: ${BOLD}$SCRIPT_LOG${RESET}"
    if [ "$HAS_ERROR" -eq 1 ]; then
        echo -e "${RED}❌ Log de erros salvo em: ${BOLD}$ERROR_LOG${RESET}"
    fi
    echo ""
    
    return 0
}

#==============================================================================
# EXECUÇÃO
#==============================================================================

main "$@"
exit $?