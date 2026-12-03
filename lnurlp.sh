#!/bin/sh
# lnurlp.sh - LNURL-pay-Antwort einer Lightning-Adresse abfragen und vergleichen
#
# Aufruf:
#   lnurlp.sh user@walletofsatoshi.com   JSON von der URL ausgeben
#   lnurlp.sh datei.json                 "text/identifier" aus der Datei lesen,
#                                        URL abfragen, diff Datei <-> aktuell
#   lnurlp.sh -u datei.json              wie oben, danach Datei mit dem aktuellen
#                                        Stand ueberschreiben (nur bei Abweichung)
#
# Exit-Codes: 0 = OK / identisch / aktualisiert, 1 = Abweichung (diff), 2 = Fehler
#
# Abhaengigkeiten: POSIX-Tools (sed, tr, diff) + curl ODER wget (POSIX kennt
# keinen HTTP-Client). Optional jq: dann werden beide JSON-Staende vor dem
# Vergleich normalisiert (sortierte Schluessel, einheitliche Formatierung).

set -u

die() { printf '%s\n' "$*" >&2; exit 2; }

usage() {
    printf 'Aufruf: %s user@walletofsatoshi.com\n' "${0##*/}" >&2
    printf '        %s [-u] datei.json\n' "${0##*/}" >&2
    printf '  -u  Datei nach dem Vergleich mit dem aktuellen Stand ueberschreiben\n' >&2
    exit 2
}

# Lightning-Adresse -> URL
addr_to_url() {
    addr=$1
    case $addr in
        *@*@*|@*|*@) return 1 ;;
        *@*) ;;
        *) return 1 ;;
    esac
    user=${addr%@*}
    host=${addr#*@}
    case $user in *[!A-Za-z0-9._+-]*) return 1 ;; esac
    case $host in *[!A-Za-z0-9.-]*) return 1 ;; esac
    # Wallet of Satoshi liefert LNURL unter anderer Domain aus
    case $host in
        walletofsatoshi.com) host=livingroomofsatoshi.com ;;
    esac
    printf 'https://%s/.well-known/lnurlp/%s\n' "$host" "$user"
}

# URL abrufen, Body auf stdout
fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 20 -H 'Accept: application/json' "$1"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- -T 20 --header='Accept: application/json' "$1"
    else
        die "Weder curl noch wget gefunden."
    fi
}

# "text/identifier" aus gespeicherter Antwort ziehen. Das Feld "metadata" ist
# ein JSON-String mit eingebettetem Array, z.B.
#   "metadata":"[[\"text/plain\",\"...\"],[\"text/identifier\",\"user@host\"]]"
identifier_from_file() {
    tr -d '\n\r' < "$1" |
        sed -n 's/.*text\/identifier[^@]*[^A-Za-z0-9._+-]\([A-Za-z0-9._+-][A-Za-z0-9._+-]*@[A-Za-z0-9.-][A-Za-z0-9.-]*\).*/\1/p'
}

# Normalisieren (falls jq vorhanden), sonst unveraendert
normalize() {
    src=$1; dst=$2
    if command -v jq >/dev/null 2>&1 && jq -S . "$src" > "$dst" 2>/dev/null; then
        :
    else
        cp "$src" "$dst"
    fi
}

update=0
while getopts uh opt; do
    case $opt in
        u) update=1 ;;
        *) usage ;;
    esac
done
shift $((OPTIND - 1))

[ $# -eq 1 ] || usage
arg=$1

if [ "$update" -eq 1 ] && [ ! -f "$arg" ]; then
    die "-u erfordert eine vorhandene Datei: $arg"
fi

if [ -f "$arg" ]; then
    # ---- Datei-Modus: diff ------------------------------------------------
    ident=$(identifier_from_file "$arg")
    [ -n "$ident" ] || die "Kein text/identifier in '$arg' gefunden."
    url=$(addr_to_url "$ident") || die "Ungueltige Adresse in Datei: $ident"

    tmpdir=${TMPDIR:-/tmp}/lnurlp.$$
    ( umask 077 && mkdir "$tmpdir" ) || die "Kein Tempverzeichnis."
    trap 'rm -rf "$tmpdir"' EXIT
    trap 'exit 2' HUP INT TERM

    fetch "$url" > "$tmpdir/remote.raw" || die "Abruf fehlgeschlagen: $url"
    [ -s "$tmpdir/remote.raw" ] || die "Leere Antwort von $url"

    normalize "$arg" "$tmpdir/local.json"
    normalize "$tmpdir/remote.raw" "$tmpdir/remote.json"

    printf '# %s  <->  %s\n' "$arg" "$url" >&2
    diff -u "$tmpdir/local.json" "$tmpdir/remote.json" > "$tmpdir/out"
    rc=$?
    case $rc in
        0) printf 'Keine Abweichung.\n' >&2; exit 0 ;;
        1) sed -e "1s|^--- .*|--- $arg|" -e "2s|^+++ .*|+++ $url|" "$tmpdir/out"
           if [ "$update" -eq 1 ]; then
               # Nur ueberschreiben, wenn die Antwort wie ein JSON-Objekt aussieht
               head=$(tr -d ' \t\r\n' < "$tmpdir/remote.raw" | cut -c1)
               [ "$head" = "{" ] || die "Antwort ist kein JSON-Objekt, Datei bleibt unveraendert."
               { cat "$tmpdir/remote.raw"; printf '\n'; } | sed '${/^$/d;}' > "$tmpdir/new" \
                   || die "Aktualisierung fehlgeschlagen."
               cat "$tmpdir/new" > "$arg" || die "Schreiben nach '$arg' fehlgeschlagen."
               printf "'%s' aktualisiert.\n" "$arg" >&2
               exit 0
           fi
           exit 1 ;;
        *) die "diff fehlgeschlagen." ;;
    esac
else
    # ---- Adress-Modus: JSON ausgeben -------------------------------------
    url=$(addr_to_url "$arg") || die "Weder Datei noch gueltige Adresse: $arg"
    fetch "$url" || die "Abruf fehlgeschlagen: $url"
    printf '\n'
fi
