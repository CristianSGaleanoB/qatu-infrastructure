# Command-line tools for the local cluster, so a machine only needs Docker.
FROM hashicorp/terraform:1.9.8 AS terraform
FROM grafana/k6:1.3.0 AS k6

FROM alpine/k8s:1.32.13
RUN apk add --no-cache openssl
COPY --from=terraform /bin/terraform /usr/local/bin/terraform
COPY --from=k6 /usr/bin/k6 /usr/local/bin/k6
ENV KUBECONFIG=/state/kubeconfig TF_VAR_kubeconfig_path=/state/kubeconfig TF_IN_AUTOMATION=true TF_INPUT=false
WORKDIR /repo
