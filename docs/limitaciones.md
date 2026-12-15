# Limitaciones encontradas y cómo se resolvieron

Cada limitación tiene: qué pasó, evidencia, qué requisito afecta, la alternativa aplicada y cómo
volver a la solución ideal si la limitación desaparece.

---

## L1. El directorio de la UDI no permite crear identidades administradas

**Qué pasó:** al crear el clúster AKS con identidad administrada (`SystemAssigned`), Azure rechazó la
operación porque el directorio (tenant) de la universidad alcanzó su cupo de objetos.

**Evidencia:**

- Ejecuciones de GitHub Actions `terraform apply` fallidas: 13/12/2026 05:24 y 14:45 (hora de Bolivia).
  Runs `49092387406` y `49148963868`.
- Error devuelto por Azure:

  ```
  FailedIdentityOperation: Identity operation for resource '.../managedClusters/aks-clinica-produccion'
  failed ... "The directory object quota limit for the Tenant has been exceeded. Please ask your
  administrator to increase the quota limit or delete objects to reduce the used quota."
  ```

- Cupo del directorio consultado con
  `az rest --method get --url "https://graph.microsoft.com/v1.0/organization?$select=displayName,directorySizeQuota"`:

  | Directorio | Usados | Total |
  |---|---|---|
  | Universidad para el Desarrollo y la Innovación (`udivirtual.com.bo`) | 295 486 | 300 000 |

  Aunque el contador muestra espacio libre, la creación sigue fallando (los objetos eliminados
  recientemente también ocupan cupo durante 30 días). *(Adjuntar captura.)*

**Requisitos afectados y alternativa aplicada:**

| Requisito | Solución ideal | Alternativa aplicada | ¿Cumple? |
|---|---|---|---|
| 3 · Identidad del AKS | Identidad administrada | Service principal existente (`gh-clinica-los-andes`) con un secreto guardado solo en GitHub Secrets | Sí |
| 3 · AKS descarga del ACR sin admin | `AcrPull` a la identidad kubelet | `AcrPull` al service principal | Sí |
| 4 · Secreto de Key Vault en el pod | Add-on Key Vault de AKS (identidad administrada) | Secrets Store CSI Driver + proveedor de Azure instalados con Helm (`helm_release`), autenticados con el service principal (Secret `secrets-store-creds`, `nodePublishSecretRef`). La contraseña se monta en `/mnt/secretos/db-password` | Sí |
| 4 · PostgreSQL cifrado con clave propia (CMK) | Identidad asignada por el usuario con acceso a la clave | **No hay alternativa**: Azure exige una identidad administrada. Código escrito y desactivado con `cmk_habilitado = false` (`infra/basedatos.tf`). El servidor queda cifrado con la clave administrada por Microsoft (cifrado en reposo activo, pero sin control propio de la clave) | No *(limitación)* |

**Riesgo de la alternativa:** un service principal con secreto es menos seguro que una identidad
administrada (el secreto puede filtrarse y caduca). Mitigaciones: el secreto vive solo en GitHub
Secrets, caduca en 1 año y el service principal no se usa para nada fuera de este proyecto.

Con el CSI driver el riesgo crece: el secreto del service principal también queda dentro del
clúster (Secret `secrets-store-creds` en el namespace `clinica`) y en el estado de Terraform. Además
es el mismo service principal que usa GitHub Actions para desplegar, así que tiene más permisos de
los que necesita para leer un secreto. Lo correcto sería un service principal aparte con solo
`Key Vault Secrets User`, pero crearlo también consume cupo del directorio (L1). Mitigaciones
aplicadas: el Secret solo existe en el namespace de la API, el estado de Terraform está en una
cuenta de almacenamiento privada y el Key Vault solo acepta conexiones desde la subred del clúster
y desde la IP del runner de turno.

**Cómo volver a la solución ideal:** en una suscripción de otro directorio, poner
`usar_identidad_administrada = true` (y `cmk_habilitado = true`) en el `.tfvars` y ejecutar `apply`.
Con `usar_identidad_administrada = true` Terraform activa el add-on de Key Vault de AKS, no instala el
chart de Helm ni crea `secrets-store-creds`, y el `SecretProviderClass` pasa a usar la identidad del
add-on (`infra/plantillas/secret-provider-class.yaml.tftpl`).

Ojo con la CMK: Azure solo permite elegirla **al crear** el servidor PostgreSQL. Activarla sobre un
servidor existente lo reemplaza (se pierden los datos), así que hay que hacerlo en un despliegue
nuevo o después de un `destroy`. Además activa la protección contra purga del Key Vault, que ya no se
puede desactivar.

---

## L2. Sin zonas de disponibilidad en la región más cercana

**Qué pasó:** con la región `brazilsouth` el clúster falló al pedir nodos en las zonas 1 y 2:

```
AvailabilityZoneNotSupported: The zone(s) '2' for resource 'sistema' is not supported.
The supported zones for location 'brazilsouth' are ''
```

**Evidencia:** el workflow (`plan`) consulta, para cada región permitida por la política de Azure for
Students, qué tamaños de VM de 2 vCPU están habilitados para la suscripción y en qué zonas
(`Microsoft.Compute/skus`). Resultado (13/12/2026):

| Región | B2s | B2s_v2 | B2as_v2 | D2s_v5 | D2as_v5 |
|---|---|---|---|---|---|
| brazilsouth | ❌ | ❌ | ❌ | ❌ | ❌ |
| francecentral | ❌ | ❌ | ❌ | ❌ | ❌ |
| belgiumcentral | ❌ | ❌ | ❌ | ❌ | ❌ |
| northcentralus | ❌ | ❌ | sin zonas | ❌ | sin zonas |
| **southafricanorth** | ❌ | **✅ zonas 1-3** | ✅ zonas 1-3 | ✅ zonas 1-3 | ✅ zonas 1-3 |

❌ = `NotAvailableForSubscription` (restricción de la oferta Azure for Students).

**Decisión:** `southafricanorth` con `Standard_B2s_v2` (2 vCPU, 8 GB). Es la única región permitida que
ofrece zonas para un tamaño de 2 vCPU, lo que permite 2 nodos en zonas distintas dentro de la
cuota de 4 vCPU (requisito 3).

**Consecuencia:** más latencia de red desde Bolivia que una región de Sudamérica. No afecta la
latencia medida por la API (`p95 < 500 ms` se mide en el servidor), pero sí la que percibe el
paciente. En producción real se elegiría `brazilsouth` con una suscripción de pago.

---

## L3. Azure sin capacidad para PostgreSQL en southafricanorth

**Qué pasó:** el 13/12/2026 a las 16:20 el servidor PostgreSQL Flexible se creó y funcionó (bloque 2,
run `49158753619`: la API de prueba se conectó por IP privada y con TLS). Desde las 18:10, con **el mismo
código**, Azure rechazó la creación del servidor en todos los intentos:

```
Status: "RegionalAllocationFailed"
Message: "We do not have sufficient capacity for the requested compute size in this region."
```

**Evidencia: intentos (hora de Bolivia, 13/12/2026)**

| Hora | Run | Cambio probado | Resultado |
|---|---|---|---|
| 16:20 | `49158753619` | B1ms, zona 1 (bloque 2) | ✅ Creado y verificado (conexión privada con TLS) |
| 18:10 | `49170072152` | Mismo código + bloque 3 | ❌ `RegionalAllocationFailed` |
| 18:17 | `49171156518` | Reintento sin cambios | ❌ `RegionalAllocationFailed` |
| 18:21 | `49171614243` | Sin zona fija (Azure elige) | ❌ `RegionalAllocationFailed` |
| 18:25 | `49172047596` | Tamaño mayor `B_Standard_B2s` | ❌ `RegionalAllocationFailed` |
| 19:35 | `49178915290` | Bloques 3 y 4 completos | ❌ `RegionalAllocationFailed` (el resto, 35 recursos, sí se creó) |
| 21:00 | `49188235554` | Bloques 1 a 5 completos | ❌ `RegionalAllocationFailed` |
| 21:13 | `49189371737` | Reintento con el resto ya creado | ❌ `RegionalAllocationFailed` |
| 21:28 | `49191877305` | Reintento sin cambios | ❌ `RegionalAllocationFailed` |
| 14/12 07:21 | `49274453405` | Reintento al día siguiente | ❌ `RegionalAllocationFailed` |
| 14/12 08:55 | `49290693015` | **Otra suscripción** (otro integrante), región `chilecentral`, B1ms | ❌ `RegionalAllocationFailed` |
| 14/12 09:00 | `49292607943` | Misma suscripción y región, **General Purpose `GP_Standard_D2ds_v5`** | ✅ Creado; API, secreto, TLS y política verificados |

Después de cada intento fallido se ejecutó `destroy` para no consumir crédito (último: run `49189886008`).

**Evidencia: no es una restricción de la suscripción ni un error del código.** El workflow consulta qué
tamaños de PostgreSQL ofrece Azure a esta suscripción en la región (`az postgres flexible-server list-skus`,
run `49182624763`, 20:10):

```
Región: southafricanorth
Standard_B1ms  zonas=1,2,3
Standard_B2s   zonas=1,2,3
Standard_B2ms  zonas=1,2,3
...
```

Los tamaños usados **están ofrecidos y habilitados** en las tres zonas; aun así la creación falla. A diferencia
de L2 (`NotAvailableForSubscription`, restricción de la oferta), aquí el error es `RegionalAllocationFailed`:
falta de capacidad física de Azure en el centro de datos, algo que el cliente no puede resolver.

**Por qué no se cambió de región:** el servidor debe estar en la misma región que la VNet y el clúster, y
`southafricanorth` es la única región permitida con zonas para los nodos (L2). Cambiar de región para tener
PostgreSQL implicaría perder los dos nodos en zonas distintas (requisito 3).

**Requisitos afectados:**

| Requisito | Estado |
|---|---|
| 4 · PostgreSQL privado + secreto desde Key Vault | ✅ Demostrado en el run `49158753619` (antes de la falta de capacidad) |
| 5-8 · API en AKS, resiliencia, HPA | ⏳ Código listo y validado (`plan`, imagen construida, Trivy 0 CRITICAL); la prueba en vivo depende de que Azure tenga capacidad |
| 10-11 · Monitoreo, alertas, datos personales | ✅ Infraestructura creada en el run `49178915290`; ⏳ sin datos de la API hasta que exista la base |

**Cambio que se mantiene:** el servidor no fija zona (`zona_bd = null`) para que Azure lo ubique donde
haya capacidad.

**Decisión final:** tras 13 horas sin capacidad, el grupo cambió a la suscripción de otro integrante
(sección "Cambio de suscripción" del README), cuyas regiones permitidas incluyen `chilecentral` (más
cercana a Bolivia, con zonas para `B2s_v2`). Ahí tampoco había capacidad para Burstable, pero sí para
**General Purpose** (`GP_Standard_D2ds_v5`, 2 vCores, 8 GB).

**Costo de la alternativa:** General Purpose cuesta varias veces más por hora que `B1ms`. Se mitiga
destruyendo la plataforma al final de cada sesión y se registra en el control de gasto (requisito 13).
En cuanto haya capacidad Burstable se puede volver a `B_Standard_B1ms` cambiando `sku_bd`.

Microsoft documenta que las ofertas de programa como Azure for Students tienen acceso limitado a
regiones para PostgreSQL y que la salida es pedir cuota, algo que las suscripciones gratuitas no pueden
hacer ([Resolve capacity errors](https://learn.microsoft.com/azure/postgresql/troubleshoot/how-to-resolve-capacity-errors)).

---

## L4. La solución ContainerInsights queda sin etiquetas

**Qué pasó:** el agente de monitoreo de AKS crea por su cuenta la solución
`ContainerInsights(log-clinica-produccion)` en el grupo de la plataforma, sin etiquetas. El control del
workflow la detecta (run `49292607943`): es el único recurso sin etiquetas en el grupo de la plataforma y
en el grupo `MC_*` de AKS.

**Por qué no la bloquea la política:** la asignación de la política se crea al final del `apply`, después
del clúster, justamente para que el agente pueda crear esa solución (si no, el clúster fallaría).

**Alternativa:** documentada como excepción conocida. Mejora posible: crear la solución desde Terraform
(`azurerm_log_analytics_solution`) con etiquetas antes del clúster.

---

## L5. Container Insights no envía datos con service principal (consecuencia de L1)

**Qué pasó:** con el clúster en modo service principal (L1), el agente de monitoreo de AKS arranca en
modo *legacy auth* (clave del workspace) y no logra registrarse. Durante la sesión de pruebas del
14/12/2026 no llegó ningún dato a Log Analytics (ni logs ni inventario), así que la alerta de errores no se
disparó aunque se inyectó un 30 % de errores durante 15 minutos (run `49300638455`).

**Evidencia:**

- Diagnóstico del agente (run `49304682162`):

  ```
  *** setting up oneagent in legacy auth mode ***
  Error resolving host during the onboarding request. Workspace might be deleted.
  ```

  El workspace existe y acepta ingesta pública (`publicNetworkAccessForIngestion: Enabled`).
- El modo moderno (autenticación con Entra ID) exige identidad administrada. Se comprobó de nuevo en la
  suscripción nueva (run del 14/12, prueba `cupo-identidad`):
  `The directory object quota limit for the Tenant has been exceeded`.

**Alternativa aplicada (`infra/monitoreo-fluentbit.tf`):**

| Necesidad | Solución ideal | Alternativa aplicada |
|---|---|---|
| Logs de la API en Log Analytics (req. 10 y 11) | Container Insights → `ContainerLogV2` | **Fluent Bit** (DaemonSet, chart oficial) lee solo los logs del contenedor `api` y los envía por la **Logs Ingestion API** (endpoint + regla de recolección) a la tabla `ApiCitas_CL`, autenticado con el service principal (rol *Monitoring Metrics Publisher* solo sobre esa regla) |
| Alerta de nodo caído | Consulta a `KubeNodeInventory` | **Métrica de plataforma** de AKS `kube_node_status_condition` (no necesita agente) |
| Alerta de reinicios / pods caídos | Consulta a `KubePodInventory` | **Métrica de plataforma** `kube_pod_status_ready` del namespace de la API |

`ApiCitas_CL` tiene las mismas columnas que `ContainerLogV2` (`PodName`, `PodNamespace`, `ContainerName`,
`LogMessage`) más `NodeName`, así que el tablero, las alertas de errores y latencia y la consulta de datos
personales no cambian.

**Cómo volver a la solución ideal:** con identidad administrada, `container_insights = true`.

**Resultado de la alternativa (14/12/2026, runs `49327147600` y siguientes):**

- Fluent Bit envía y Azure acepta los lotes: `http_status=204, table=ApiCitasEntrada` (run `49329420773`).
- Consulta al workspace (run `49329603772`): 598 peticiones en `ApiCitas_CL`, 100 % de disponibilidad,
  p95 = 23 ms, repartidas entre los 2 pods y los 2 nodos; 110 citas con nombre y CI enmascarados, **0 sin
  enmascarar** (requisito 11).
- Alertas: `alerta-pods` (métrica) se disparó durante el despliegue y se resolvió sola; `alerta-errores`
  (logs) se disparó a las 16:13 UTC, unos 5 minutos después de inyectar `ERROR_RATE=0.3`
  (run `49329932370`). Los correos llegan al grupo de acciones.

## L6. El correo de prueba del grupo de acciones no está disponible

**Qué pasó:** para comprobar que el correo de alertas llega, se intentó enviar una notificación de prueba
del grupo de acciones (`az monitor action-group test-notifications create`). Azure la rechazó:
`(Conflict) Free subscription not supported` (run 49503933646, 15/12/2026).

**Alternativa aplicada:** la prueba `correo` quita y vuelve a agregar el receptor (Azure reenvía el aviso
de "agregado al grupo de acciones") y el correo se comprobó con una alerta real: la prueba
`alerta-errores` (run 49503552001) disparó la alerta a las 09:09:53 UTC y el aviso de resolución llegó a
las 09:45:52 UTC.
