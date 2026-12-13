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

## L3. Falta de capacidad para PostgreSQL en la zona 1 de southafricanorth

**Qué pasó:** el 13/12/2026, con el servidor fijado en la zona 1, la creación de PostgreSQL Flexible
(`B_Standard_B1ms`) falló dos veces seguidas (runs `49170072152` y `49171156518`), aunque una hora
antes el mismo código había funcionado (run `49158753619`):

```
RegionalAllocationFailed: We do not have sufficient capacity for the requested compute size in this region.
```

Después se probó sin zona fija (run `49171614243`) y con un tamaño mayor, `B_Standard_B2s`
(run `49172047596`): el mismo error. La falta de capacidad era de toda la región para PostgreSQL
Burstable, no de una zona. Se destruyó lo creado (run `49172450454`) para no gastar crédito y se
reintentó más tarde: a las 19:35 (run `49178915290`) seguía sin capacidad, mientras que todo lo
demás, incluido el monitoreo del bloque 4, se creó bien. Se destruyó de nuevo (run `49179939956`).

**Decisión:** no fijar la zona del servidor (`zona_bd = null`); Azure lo ubica en una zona con
capacidad. La API sigue repartida en dos zonas; la base de datos está en una sola zona en cualquier
caso (sin alta disponibilidad, que Burstable no ofrece), así que no se pierde resiliencia.
