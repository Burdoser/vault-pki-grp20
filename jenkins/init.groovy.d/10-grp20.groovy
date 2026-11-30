import jenkins.model.Jenkins
import jenkins.model.JenkinsLocationConfiguration
import com.cloudbees.plugins.credentials.CredentialsScope
import com.cloudbees.plugins.credentials.SystemCredentialsProvider
import com.cloudbees.plugins.credentials.domains.Domain
import com.cloudbees.plugins.credentials.impl.UsernamePasswordCredentialsImpl
import org.jenkinsci.plugins.plaincredentials.impl.StringCredentialsImpl
import hudson.plugins.git.BranchSpec
import hudson.plugins.git.GitSCM
import hudson.plugins.git.UserRemoteConfig
import org.jenkinsci.plugins.workflow.cps.CpsScmFlowDefinition
import org.jenkinsci.plugins.workflow.job.WorkflowJob

def jenkins = Jenkins.get()
def secretsFile = new File('/etc/grp20/jenkins-secrets.env')

def props = [:]
if (secretsFile.exists()) {
    secretsFile.eachLine { line ->
        line = line.trim()
        if (line && !line.startsWith('#') && line.contains('=')) {
            def parts = line.split('=', 2)
            props[parts[0].trim()] = parts[1].trim().replaceAll('^["\']|["\']$', '')
        }
    }
}

def store = SystemCredentialsProvider.getInstance().getStore()

def upsertUserPass = { String id, String user, String pass, String desc ->
    def existing = store.getCredentials(Domain.global()).find { it.id == id }
    if (existing != null) {
        store.removeCredentials(Domain.global(), existing)
    }
    store.addCredentials(Domain.global(),
        new UsernamePasswordCredentialsImpl(CredentialsScope.GLOBAL, id, desc, user, pass))
    println "credential ${id} enregistre"
}

def upsertSecret = { String id, String secret, String desc ->
    def existing = store.getCredentials(Domain.global()).find { it.id == id }
    if (existing != null) {
        store.removeCredentials(Domain.global(), existing)
    }
    store.addCredentials(Domain.global(),
        new StringCredentialsImpl(CredentialsScope.GLOBAL, id, desc,
            hudson.util.Secret.fromString(secret)))
    println "credential ${id} enregistre"
}

if (props.DOCKERHUB_USER && props.DOCKERHUB_TOKEN) {
    upsertUserPass('dockerhub-token', props.DOCKERHUB_USER, props.DOCKERHUB_TOKEN,
        'Docker Hub access token')
} else {
    println 'DOCKERHUB_USER/DOCKERHUB_TOKEN absents : dockerhub-token non cree'
}

if (props.GITHUB_USER && props.GITHUB_TOKEN) {
    upsertUserPass('github-token', props.GITHUB_USER, props.GITHUB_TOKEN,
        'GitHub personal access token')
}

def gitUrl = props.GIT_URL ?: 'file:///opt/grp20'
def branch = props.GIT_BRANCH ?: '*/master'
def jobName = 'grp20-vault-demo'

def job = jenkins.getItem(jobName)
if (job == null) {
    job = jenkins.createProject(WorkflowJob, jobName)
}
job.setDescription('Groupe 20 - Vault + OpenSSL + cert-manager (CI/CD)')

def credId = (gitUrl.startsWith('http') && props.GITHUB_TOKEN) ? 'github-token' : null
def scm = new GitSCM(
    [new UserRemoteConfig(gitUrl, null, null, credId)],
    [new BranchSpec(branch)],
    false, [], null, null, [])
def definition = new CpsScmFlowDefinition(scm, 'Jenkinsfile')
definition.setLightweight(true)
job.setDefinition(definition)
job.save()
println "job ${jobName} configure sur ${gitUrl} (${branch})"

def location = JenkinsLocationConfiguration.get()
if (location.getUrl() == null || location.getUrl().contains('localhost')) {
    location.setUrl('http://jenkins.local:8080/')
    location.save()
}

jenkins.save()
