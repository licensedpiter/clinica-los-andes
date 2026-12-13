#!/usr/bin/env bash
# Simula el uso de la clínica: consultas de agenda y nuevas citas.
# Uso: ./scripts/trafico.sh <IP-o-dominio> [consultas por segundo, por defecto 2]
# Al detenerlo con Ctrl+C muestra cuántas respuestas fueron exitosas.
DESTINO="$1"; RPS="${2:-2}"
if [ -z "$DESTINO" ]; then echo "Uso: $0 <IP-o-dominio> [consultas por segundo]"; exit 1; fi
ok=0; fallas=0
resumen() {
  total=$((ok + fallas)); echo
  echo "Total: $total  ·  exitosas: $ok  ·  fallidas: $fallas"
  [ "$total" -gt 0 ] && echo "Disponibilidad observada: $(awk "BEGIN { printf \"%.2f\", 100*$ok/$total }") %"
  exit 0
}
trap resumen INT
pausa=$(awk "BEGIN { printf \"%.3f\", 1/$RPS }")
while true; do
  if [ $((RANDOM % 5)) -eq 0 ]; then
    codigo=$(curl -s -o /dev/null -m 3 -w "%{http_code}" -X POST "http://$DESTINO/citas/demo?n=1")
    ruta="POST /citas/demo"; esperado=201
  else
    codigo=$(curl -s -o /dev/null -m 3 -w "%{http_code}" "http://$DESTINO/citas?fecha=$(date +%F)")
    ruta="GET  /citas     "; esperado=200
  fi
  if [ "$codigo" = "$esperado" ]; then ok=$((ok + 1)); else fallas=$((fallas + 1)); fi
  printf '%s  %s  %s\n' "$(date +%H:%M:%S)" "$ruta" "$codigo"
  sleep "$pausa"
done
