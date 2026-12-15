namespace FamilyShield.Agent.Services;

public interface IEnrollmentActivityGate
{
    bool EnrollmentSamplingPaused { get; }
    void PauseEnrollmentSampling();
    bool ResetEnrollmentCarry();
    void ResumeEnrollmentSampling();
}
