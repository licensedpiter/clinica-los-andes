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
| 4 · Secreto de Key Vault en el pod | Add-on Key Vault + workload identity | Secrets Store CSI Driver instalado con Helm, autenticado con el service principal | Sí *(bloque 2)* |
| 4 · PostgreSQL cifrado con clave propia (CMK) | Identidad asignada por el usuario con acceso a la clave | **No hay alternativa**: Azure exige una identidad administrada. Código escrito y desactivado con `cmk_habilitado = false` | No *(limitación)* |

**Riesgo de la alternativa:** un service principal con secreto es menos seguro que una identidad
administrada (el secreto puede filtrarse y caduca). Mitigaciones: el secreto vive solo en GitHub
Secrets, caduca en 1 año y el service principal no se usa para nada fuera de este proyecto.

**Cómo volver a la solución ideal:** en una suscripción de otro directorio, poner
`usar_identidad_administrada = true` (y `cmk_habilitado = true`) en el `.tfvars` y ejecutar `apply`.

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
