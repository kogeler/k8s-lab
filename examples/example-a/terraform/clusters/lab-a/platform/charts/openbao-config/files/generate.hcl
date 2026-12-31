# A new random value as version cas + 1 of kv/<secret>. The caller gets no value back, and needs the right to do each step itself.
input {
  field "string" "secret" {
    required = true
  }
  field "string" "policy" {
    required = true
  }
  field "int" "cas" {
    required = true
  }
}

flow "secret" {
  request "generate" {
    operation = "read"
    path = {
      eval_source = "template"
      eval_type   = "string"
      template    = "sys/policies/password/{{ .input.policy }}/generate"
    }
  }
  request "store" {
    operation = "update"
    path = {
      eval_source = "template"
      eval_type   = "string"
      template    = "kv/data/{{ .input.secret }}"
    }
    data = {
      options = {
        cas = {
          eval_source = "input"
          eval_type   = "int"
          field_name  = "cas"
        }
      }
      data = {
        value = {
          eval_source    = "response"
          eval_type      = "string"
          flow_name      = "secret"
          response_name  = "generate"
          field_selector = ["data", "password"]
        }
        # What the next one is made by.
        policy = {
          eval_source = "input"
          eval_type   = "string"
          field_name  = "policy"
        }
        created = {
          eval_source = "template"
          eval_type   = "string"
          template    = "{{ timestamp \"2006-01-02T15:04:05Z\" }}"
        }
      }
    }
  }
}
