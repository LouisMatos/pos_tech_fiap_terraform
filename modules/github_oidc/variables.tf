variable "github_org" {
  description = "Organizacao/usuario dono dos repos no GitHub"
  type        = string
}

variable "repos" {
  description = "Mapa nome-do-repo => permissoes IAM do workflow: policy ARNs gerenciadas e/ou uma policy inline (JSON) escopada ao que o workflow chama"
  type = map(object({
    policy_arns   = optional(list(string), [])
    inline_policy = optional(string)
  }))
}
