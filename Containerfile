FROM quay.io/operator-framework/ansible-operator:v1.38.0

ENV HOME=/opt/ansible
WORKDIR ${HOME}

COPY requirements.yml ${HOME}/requirements.yml
RUN ansible-galaxy collection install -r ${HOME}/requirements.yml \
    && chmod -R ug+rwx ${HOME}/.ansible

COPY watches.yaml ${HOME}/watches.yaml
COPY roles/ ${HOME}/roles/

USER 1001
