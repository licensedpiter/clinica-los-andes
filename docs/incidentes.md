# Guía de incidentes – Clínica Los Andes

Para las fallas que el docente puede provocar en la defensa. Antes de empezar, desde una terminal con
Azure CLI y kubectl:

```bash
az aks get-credentials -g rg-clinica-produccion -n aks-clinica-produccion --overwrite-existing
kubectl -n clinica get pods -o wide          # réplicas, nodo y reinicios (RESTARTS)
kubectl get nodes -L topology.kubernetes.io/zone
IP=$(kubectl -n clinica get service api-citas -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
```

Avisos por correo (de azure-noreply@microsoft.com): **errores > 5 %**, **latencia p95 > 500 ms**,
**pods no listos** y **nodos no listos**. Todo se ve también en el tablero
"Clínica Los Andes - API de citas (produccion)" del grupo de recursos.

## 1. Un pod se cae (/romper, /apagar)
- Qué provoca: `curl -X POST http://$IP/romper` deja la sonda de vida fallando; `/apagar` termina el proceso.
- Cómo me entero: la columna RESTARTS sube en `kubectl -n clinica get pods`; si tarda, llega la alerta de pods no listos.
- Qué hago: nada manual. Kubernetes reinicia el contenedor (sonda de vida) y mientras tanto la otra réplica, en la otra zona, atiende.
- Cómo verifico: el pod vuelve a `Running 1/1`; `curl http://$IP/ready` responde `lista`; en el tablero la disponibilidad no baja del SLO.

## 2. La API se queda sin memoria (/memoria)
- Qué provoca: `curl -X POST "http://$IP/memoria?mb=100"` varias veces hasta pasar el límite de memoria del contenedor.
- Cómo me entero: `kubectl -n clinica describe pod <pod>` muestra `OOMKilled` en el último estado; RESTARTS sube.
- Qué hago: nada manual; Kubernetes mata el contenedor que pasa su límite y lo reinicia limpio. El límite evita que afecte a otros pods del nodo.
- Cómo verifico: el pod vuelve a `Running` y `/ready` responde `lista`.

## 3. La API devuelve errores (ERROR_RATE)
- Qué provoca: `kubectl -n clinica set env deployment/api-citas ERROR_RATE=0.3` (30 % de respuestas con error).
- Cómo me entero: correo **"Fired: API: tasa de errores mayor a 5 %"** en unos 5 a 10 minutos (en la prueba del 15/12 llegó a los 7 minutos); en el tablero sube la tasa de errores.
- Qué hago: buscar el cambio reciente (`kubectl -n clinica rollout history deployment/api-citas`) y quitarlo: `kubectl -n clinica set env deployment/api-citas ERROR_RATE=0`.
- Cómo verifico: `kubectl -n clinica rollout status deployment/api-citas`; la tasa de errores vuelve a 0 en el tablero y llega el correo **"Resolved"** (puede tardar unos 20 minutos).

## 4. La API está lenta (LATENCIA_EXTRA_MS)
- Qué provoca: `kubectl -n clinica set env deployment/api-citas LATENCIA_EXTRA_MS=800`.
- Cómo me entero: correo **"Fired: API: latencia p95 mayor a 500 ms"**; en el tablero la línea de p95 pasa el umbral.
- Qué hago: `kubectl -n clinica set env deployment/api-citas LATENCIA_EXTRA_MS=0`.
- Cómo verifico: p95 vuelve a unos 20–30 ms en el tablero y llega el "Resolved".

## 5. Se cae un nodo o una zona
- Qué provoca: `kubectl drain <nodo> --ignore-daemonsets --delete-emptydir-data` (o el docente detiene una VM).
- Cómo me entero: `kubectl get nodes` muestra el nodo `NotReady` o `SchedulingDisabled`; alerta de nodos no listos.
- Qué hago: nada urgente. Las réplicas se reprograman en el otro nodo (otra zona) y el PDB impide quedarse sin réplicas. Al terminar: `kubectl uncordon <nodo>`.
- Cómo verifico: `kubectl -n clinica get pods -o wide` muestra las réplicas `Running`; la disponibilidad no baja (en la prueba de resiliencia fue 100 %, 808 de 808).

## 6. La base de datos está detenida
- Qué provoca: `az postgres flexible-server stop -g rg-clinica-produccion -n <servidor>`.
- Cómo me entero: `/ready` responde `sin base de datos` (503); los pods dejan de estar listos (alerta de pods) y suben los errores (alerta de errores).
- Qué hago: `az postgres flexible-server start -g rg-clinica-produccion -n <servidor>` (tarda unos minutos). El nombre del servidor: `az postgres flexible-server list -g rg-clinica-produccion -o table`.
- Cómo verifico: `/ready` vuelve a `lista`, los pods vuelven a `1/1` y llegan los "Resolved".

## 7. Se borran datos (pérdida de citas)
- Qué provoca: un `DELETE` o un error de la aplicación que borra citas.
- Cómo me entero: `curl http://$IP/citas/resumen` muestra menos citas de las esperadas.
- Qué hago: restaurar a un punto anterior a la pérdida, en un servidor nuevo (ver `docs/recuperacion.md` o la prueba `restauracion` del workflow) y apuntar la API al servidor restaurado.
- Cómo verifico: las citas vuelven a aparecer; en la prueba del 14/12 el RTO fue de 8 minutos y el RPO de 1 minuto.
