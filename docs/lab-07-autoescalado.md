# Laboratorio 7, actividad 2: guía para entenderlo y ejecutarlo

Esta guía explica qué hace cada pieza del autoescalado de Qatu y cómo levantarlo desde cero en otro equipo. Hay dos caminos:

| Quiero... | Camino | Necesito |
| --- | --- | --- |
| Ver Qatu autoescalar en mi equipo | [A. Clúster local con un comando](#camino-a-clúster-local-con-un-comando) | Docker, Bash y acceso a los repositorios |
| Desplegar desde GitLab en mi propio clúster | [B. Pipeline con un runner propio](#camino-b-pipeline-con-un-runner-propio) | Lo anterior, más Windows con WSL2 y rol Maintainer en el proyecto |

Para repetir la actividad basta el camino A.

## Qué hace cada pieza

| Pieza | Qué es | Qué hace en Qatu |
| --- | --- | --- |
| Imagen | Un paquete con la aplicación y todo lo que necesita | Hay una del frontend y otra del backend |
| Pod | Una copia en ejecución de una imagen | Más pods atienden más peticiones a la vez |
| Deployment | La receta de los pods de un servicio | Crea los pods y reemplaza los que fallan |
| Service | Una dirección fija delante de los pods | Reparte las conexiones entre ellos |
| Kubernetes | El sistema que ejecuta y vigila los pods | MicroK8s y k3s son versiones pequeñas para un solo equipo |
| metrics-server | Un medidor | Informa cuánta CPU usa cada pod |
| HPA | Un controlador automático (Horizontal Pod Autoscaler) | Lee esa CPU y decide cuántos pods debe haber |
| Terraform | Una herramienta que crea recursos a partir de archivos | Crea todo lo anterior, siempre igual |
| k6 | Un generador de tráfico | Simula los usuarios de la prueba de carga |
| Pipeline | Una lista de trabajos que GitLab lanza con cada cambio | Revisa, planifica, despliega y verifica |
| Runner | El programa que ejecuta esos trabajos | Corre en nuestro equipo y se conecta a GitLab |

## Cómo funciona, paso a paso

### 1. Cada pod reserva una cantidad de CPU

La CPU se mide en milésimas de núcleo: `1000m` es un núcleo completo. Cada pod del backend reserva `100m` y cada pod del frontend, `50m`. Los porcentajes del autoescalado se calculan sobre esa reserva: un backend que usa `60m` está al 60 %, y uno que usa `600m`, al 600 %. Puede superar el 100 % porque la reserva es un mínimo garantizado, no un tope.

Archivos: [`backend.tf`](../infrastructure/terraform/backend.tf) y [`frontend.tf`](../infrastructure/terraform/frontend.tf).

### 2. El HPA compara la CPU con un objetivo

| Servicio | Mínimo de pods | Máximo de pods | Objetivo de CPU |
| --- | --- | --- | --- |
| Backend | 1 | 5 | 60 % |
| Frontend | 1 | 4 | 60 % |

El cálculo es `pods necesarios = pods actuales × CPU actual ÷ CPU objetivo`, redondeado hacia arriba. Ejemplo real de la prueba: con 1 pod al 596 %, `1 × 596 ÷ 60 = 9,9`, es decir, 10 pods. Como el máximo es 5, se queda en 5.

Archivo: [`autoscaling.tf`](../infrastructure/terraform/autoscaling.tf).

### 3. Sube rápido y baja despacio

- **Para subir:** no espera, y añade como máximo 2 pods cada 15 segundos. Por eso el backend pasó de 1 a 3 y luego a 5.
- **Para bajar:** espera 60 segundos y quita 1 pod cada 15 segundos. Así una pausa breve del tráfico no elimina pods que se necesitarán enseguida.

PostgreSQL y Mosquitto no se escalan: guardan datos o sesiones, y varias copias independientes no los compartirían.

### 4. Terraform crea todo y no pelea con el HPA

`terraform plan` muestra qué va a cambiar y `terraform apply` lo aplica. Los Deployments no indican un número de pods. Si lo hicieran, cada despliegue devolvería los pods a ese número y desharía lo que decidió el HPA.

### 5. La prueba de carga provoca el autoescalado

k6 simula 60 usuarios: sube durante 30 segundos, mantiene la carga 3 minutos y baja en 15 segundos. Cada visita abre la página y consulta cinco veces las categorías, que el backend lee de PostgreSQL. La prueba falla si el 1 % o más de las peticiones da error o si algún servicio no escala.

Archivos: [`hpa.js`](../infrastructure/load-tests/hpa.js) (la carga) y [`run.sh`](../infrastructure/load-tests/run.sh) (ejecuta la carga y registra los pods).

### 6. nginx reutiliza las conexiones

En las primeras pruebas, el frontend devolvía errores `502`. nginx abría una conexión nueva hacia el backend por cada petición y agotaba los puertos disponibles. Con `keepalive` reutiliza las conexiones, y las pruebas terminan sin errores.

### 7. El pipeline despliega los cambios

```mermaid
flowchart LR
  A[Merge a main en<br/>backend o frontend] --> B[Runner de Docker:<br/>prueba y construye la imagen]
  B --> C[(Registro de GitLab)]
  B --> D[Pipeline de infrastructure]
  D --> E[Runner del clúster:<br/>plan, deploy y verify]
  E --> F[Kubernetes]
  C --> F
```

GitLab coordina el proceso, pero los trabajos se ejecutan en los runners del equipo. El runner inicia la conexión hacia GitLab, así que no hace falta abrir puertos. Si ningún runner está encendido, los trabajos quedan en espera.

Archivo: [`.gitlab-ci.yml`](../.gitlab-ci.yml).

## Camino A: clúster local con un comando

Crea un Kubernetes temporal (k3s) dentro de Docker. Terraform, kubectl, k6 y metrics-server ya vienen incluidos: no hay que instalarlos.

### A.1 Preparar el equipo

- Docker en ejecución, con unas 4 CPU y 4 GB de memoria disponibles.
- Git y Bash. En Windows, todos los comandos de este camino se ejecutan en **Git Bash**.
- Los puertos 30080 y 30300 libres.
- Acceso a los repositorios de Qatu, que son privados.

### A.2 Descargar el proyecto

```bash
base=https://gitlab.com/jala-university1/cohort-3/ES.CSSA-366.GA.T2.26.M3/SB/falco
git clone -b actividad-7-entrega $base/infrastructure.git
```

### A.3 Obtener las imágenes

**Opción 1: descargarlas del registro.** En GitLab, en **Preferences > Access tokens**, se crea un token personal con el permiso `read_registry`. Después:

```bash
docker login registry.gitlab.com     # usuario de GitLab y, como contraseña, el token
```

**Opción 2: construirlas en el equipo, sin token del registro.** En la misma terminal:

```bash
git clone -b actividad-7-entrega $base/backend.git
git clone -b actividad-7-entrega $base/frontend.git

registry=registry.gitlab.com/jala-university1/cohort-3/es.cssa-366.ga.t2.26.m3/sb/falco
docker build -t $registry/backend:local backend
docker build -t $registry/frontend:local \
  --build-arg VITE_FIREBASE_API_KEY=local \
  --build-arg VITE_FIREBASE_AUTH_DOMAIN=local.invalid \
  --build-arg VITE_FIREBASE_PROJECT_ID=qatu-local \
  --build-arg VITE_FIREBASE_APP_ID=local \
  frontend

export BACKEND_IMAGE_TAG=local FRONTEND_IMAGE_TAG=local
```

La última línea indica a `up` que use estas imágenes. Los valores de Firebase son de relleno: la página y el catálogo funcionan, pero no se puede iniciar sesión.

### A.4 Desplegar

```bash
cd infrastructure
bash infrastructure/local/qatu-local.sh up
```

Tarda unos 5 minutos. Está listo cuando aparece `Deployment verified: all checks passed.` Qatu queda en <http://localhost:30080>. El catálogo aparece vacío porque la base de datos es nueva.

### A.5 Ver el autoescalado

En una terminal se lanza la carga, que tarda unos 6 minutos:

```bash
bash infrastructure/local/qatu-local.sh test
```

Mientras tanto, en otra terminal y desde la misma carpeta, se repite este comando:

```bash
bash infrastructure/local/qatu-local.sh kubectl -n qatu get hpa,pods
```

La columna `TARGETS` muestra la CPU actual frente al objetivo, y `REPLICAS`, el número de pods. Deben subir durante la carga y volver a 1 al terminar. La prueba acaba con:

```
backend: peak of 5 replicas, minimum 1
frontend: peak of 4 replicas, minimum 1
```

El pico puede ser menor en un equipo distinto. Los resultados quedan en `infrastructure/load-tests/results`.

### A.6 Borrar todo

```bash
bash infrastructure/local/qatu-local.sh down
```

Elimina el clúster, la base de datos y el estado de Terraform. Las imágenes de Docker se conservan.

Las demás opciones y los errores frecuentes están en la [referencia del entorno local](../infrastructure/local/README.md).

## Camino B: pipeline con un runner propio

Instala MicroK8s y un runner en un Ubuntu separado dentro de WSL2. El despliegue lo hace GitLab, igual que en el clúster del equipo. Hace falta el rol **Maintainer** en el proyecto `infrastructure`, porque `main` está protegida, y unos minutos más que el camino A.

En todos los comandos, `microk8s-ana` es un ejemplo: cada persona usa un nombre propio.

### B.1 Crear el Ubuntu

En PowerShell:

```powershell
wsl --install Ubuntu-24.04 --name qatu-lab --location C:\WSL\qatu-lab --no-launch
wsl -d qatu-lab -u root
```

El segundo comando abre una terminal de administrador dentro de ese Ubuntu. Allí se activa systemd, que MicroK8s necesita:

```bash
printf '[boot]\nsystemd=true\n' > /etc/wsl.conf
exit
```

De vuelta en PowerShell, se reinicia y se entra otra vez:

```powershell
wsl --terminate qatu-lab
wsl -d qatu-lab -u root
```

### B.2 Instalar las herramientas

Dentro de `qatu-lab`:

```bash
export PATH=$PATH:/snap/bin
apt-get update && apt-get install -y ca-certificates curl gnupg jq git unzip openssl

# Terraform 1.9.8 y GitLab Runner
curl -fsSL https://apt.releases.hashicorp.com/gpg | gpg --dearmor -o /usr/share/keyrings/hashicorp.gpg
echo "deb [signed-by=/usr/share/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com noble main" > /etc/apt/sources.list.d/hashicorp.list
curl -fsSL https://packages.gitlab.com/install/repositories/runner/gitlab-runner/script.deb.sh | bash
apt-get update && apt-get install -y terraform=1.9.8-1 gitlab-runner
rm -f /home/gitlab-runner/.bash_logout     # ese archivo puede hacer fallar los trabajos

# kubectl
v=$(curl -fsSL https://dl.k8s.io/release/stable-1.32.txt)
curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/$v/bin/linux/amd64/kubectl"
chmod +x /usr/local/bin/kubectl

# MicroK8s: red interna, almacenamiento y medición de CPU
snap wait system seed.loaded
snap install microk8s --classic --channel=1.32/stable
microk8s status --wait-ready
microk8s enable dns
microk8s enable hostpath-storage
microk8s enable metrics-server
```

### B.3 Dar acceso al runner

El runner necesita el archivo de conexión al clúster y la cuenta de servicio de Firebase. Esta última se pide al equipo, o se genera en un proyecto propio de Firebase. **Nunca se sube a Git.**

```bash
install -d -m 700 -o gitlab-runner -g gitlab-runner /home/gitlab-runner/.kube
microk8s config > /home/gitlab-runner/.kube/config
chown gitlab-runner:gitlab-runner /home/gitlab-runner/.kube/config
chmod 600 /home/gitlab-runner/.kube/config

install -d -m 755 /etc/qatu
install -m 640 -o root -g gitlab-runner /mnt/c/ruta/al/firebase-admin.json /etc/qatu/firebase-admin.json
```

### B.4 Registrar el runner

1. En el proyecto `infrastructure` de GitLab: **Settings > CI/CD > Runners > New project runner**.
2. En **Tags** se escribe `microk8s-ana`. **Run untagged jobs** se deja sin marcar y **Protected** se marca.
3. GitLab muestra un token. En `qatu-lab`:

```bash
gitlab-runner register --non-interactive --url https://gitlab.com \
  --token TOKEN_DEL_RUNNER --executor shell --description microk8s-ana
systemctl restart gitlab-runner
su gitlab-runner -s /bin/bash -c "kubectl get nodes"     # debe mostrar el nodo en Ready
```

WSL apaga el Ubuntu si no hay ninguna terminal abierta en él. Esta ventana debe seguir abierta mientras se use el clúster.

### B.5 Lanzar el despliegue

En `infrastructure`, **Build > Pipelines > New pipeline**, se elige `main` y se añaden dos variables:

| Variable | Valor | Para qué |
| --- | --- | --- |
| `CLUSTER_RUNNER_TAG` | `microk8s-ana` | Elige el runner, y con él, el clúster |
| `TF_STATE_NAME` | `microk8s-ana` | Guarda el estado de Terraform de este clúster |

> **Importante:** `TF_STATE_NAME` no puede ser `microk8s` ni el de otra persona. El estado es el registro de lo que Terraform creó; si dos clústeres lo comparten, un despliegue puede dañar el otro.

Los trabajos de revisión (`check`) necesitan además un runner de Docker encendido en el proyecto. El despliegue está listo cuando `verify:deployment` termina en verde. La dirección aparece en la salida de `deploy:terraform`, como `frontend_url`.

Sin esas variables, el pipeline va al clúster del equipo. Es lo que ocurre con cada merge a `main`.

### B.6 Comprobar y probar con carga

En PowerShell:

```powershell
wsl -d qatu-lab -u root -- /snap/bin/microk8s kubectl -n qatu get hpa,pods
```

Para repetir la prueba de carga sobre este clúster, ver [Autoscaling](../infrastructure/terraform/README.md#autoscaling).

### B.7 Borrar todo

1. En GitLab, eliminar el runner en **Settings > CI/CD > Runners** y el estado propio en **Operate > Terraform states**.
2. En PowerShell, `wsl --unregister qatu-lab`. Borra ese Ubuntu con todos sus datos, sin posibilidad de recuperarlos.

## Qué se comprobó

| Prueba | Resultado |
| --- | --- |
| Camino A, opción 2, desde clones limpios de `actividad-7-entrega` (11/12/2026) | Desplegado y verificado en 5 min 11 s |
| Prueba de carga sobre ese clúster | 230.214 peticiones, 0 errores; backend 1 → 5 → 1 y frontend 1 → 4 → 1 |
| Camino B, con el runner `microk8s-cristian` (10/12/2026) | [Pipeline 3183484347](https://gitlab.com/jala-university1/cohort-3/ES.CSSA-366.GA.T2.26.M3/SB/falco/infrastructure/-/pipelines/3183484347) correcto; 228.714 peticiones, 0 errores |

La instalación del camino B se hizo una vez con un script equivalente a estos comandos; no se ha repetido siguiendo esta guía en otro equipo.

Las mediciones completas y su análisis están en la [página del laboratorio en la Wiki](https://gitlab.com/groups/jala-university1/cohort-3/ES.CSSA-366.GA.T2.26.M3/SB/falco/-/wikis/LABS/LAB-07-Kubernetes-Autoscaling).
