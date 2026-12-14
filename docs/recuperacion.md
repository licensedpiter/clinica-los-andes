# Plan de recuperación ante desastres (requisito 12)

Objetivos de la clínica: **RTO ≤ 1 hora** (tiempo hasta volver a atender) y **RPO ≤ 15 minutos**
(datos que se pueden perder como máximo).

## Qué protege a cada componente

| Componente | Qué puede pasar | Cómo se recupera | RPO | RTO esperado |
|---|---|---|---|---|
| API (pods) | Se cae un pod, un nodo o una zona | Kubernetes recrea las réplicas en la zona sana (Deployment repartido en 2 zonas, PDB) | 0 (no guarda datos) | Segundos |
| Clúster AKS completo | Se borra o queda inutilizable | `terraform apply` lo vuelve a crear desde el repositorio; el workflow vuelve a desplegar la API | 0 | ~15 min |
| Imagen de la API | Se borra el registro | El workflow la reconstruye desde `app/` y la sube al ACR | 0 | ~5 min |
| **PostgreSQL (citas)** | Borrado o corrupción de datos, error humano | **Restauración a un punto en el tiempo (PITR)** desde los respaldos automáticos (7 días) en un servidor nuevo | ≤ 5 min (respaldo continuo del log de transacciones) | ~20-30 min |
| Contraseña de la BD | Se borra el secreto | Key Vault con borrado temporal (7 días): se recupera el secreto | 0 | Minutos |
| Configuración | Cambios manuales o pérdida | Todo está en Git y se vuelve a aplicar con Terraform | 0 | ~20 min |

Respaldo de la base: `backup_retention_days = 7`, respaldos automáticos de Azure con copia continua del log
de transacciones (WAL), lo que permite restaurar a cualquier segundo dentro de la retención.

## Procedimiento: pérdida de datos en PostgreSQL

1. **Detectar** (alerta de errores, reclamos o la consulta `/citas/resumen`) y anotar la hora de la pérdida.
2. **Elegir el punto de restauración**: un momento anterior a la pérdida (en la prueba, 1 minuto antes).
3. **Restaurar en un servidor nuevo** (Azure no restaura sobre el mismo servidor): misma subred privada,
   misma zona DNS privada y **las mismas etiquetas** (sin ellas la política del grupo lo rechaza).
   La contraseña es la misma, así que el secreto de Key Vault sigue sirviendo.
4. **Reconectar la API**: cambiar `DB_HOST` del Deployment al nombre del servidor restaurado y esperar el
   rolling update. La API vuelve a estar lista cuando `/ready` responde.
5. **Verificar** con `/citas/resumen` cuántas citas se recuperaron y la hora de la última.
6. **Dejar Terraform consistente** (ver abajo).

Todo esto está automatizado en el workflow `pruebas` (`prueba = restauracion`), que además calcula el
RTO y el RPO.

## Cómo queda Terraform después de restaurar

El servidor restaurado tiene otro nombre y Terraform no lo conoce. Hay dos caminos:

**A. Adoptar el servidor restaurado (incidente real).** El restaurado pasa a ser el oficial:

```bash
terraform state rm azurerm_postgresql_flexible_server.bd
terraform import azurerm_postgresql_flexible_server.bd <id-del-servidor-restaurado>
# y en el .tfvars: nombre_servidor_bd = "<nombre-del-servidor-restaurado>" (si no, el plan lo reemplaza)
terraform plan    # debe mostrar 0 cambios en el servidor
```

Después se borra el servidor viejo (`az postgres flexible-server delete`) y `terraform apply` vuelve a
desplegar la API apuntando al servidor importado.

**B. Prueba controlada (lo que hace el grupo al final de la sesión).** El servidor original sigue existiendo:
se devuelve la API al servidor original (`terraform apply`, que vuelve a escribir `DB_HOST`) y se borra el
servidor restaurado. Así el estado de Terraform coincide con lo desplegado y `terraform destroy` funciona
(si quedara el restaurado en la subred, el destroy fallaría al borrar la subred).

## Resultado de la prueba

*(Se completa con la salida del run de la prueba `restauracion`.)*
