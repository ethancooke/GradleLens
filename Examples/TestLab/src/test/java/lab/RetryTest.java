package lab;

import org.junit.Test;
import org.junit.runner.RunWith;
import org.junit.runner.notification.Failure;
import org.junit.runner.notification.RunListener;
import org.junit.runner.notification.RunNotifier;
import org.junit.runners.BlockJUnit4ClassRunner;
import org.junit.runners.model.FrameworkMethod;
import org.junit.runners.model.InitializationError;

import static org.junit.Assert.fail;

@RunWith(RetryTest.RetryOnce.class)
public class RetryTest {
    private static int calls;

    @Test public void verifiesOrder() {
        if (++calls == 1) fail("PRIVATE_ASSERTION_SENTINEL");
    }

    @Test public void alwaysFails() {
        fail("PRIVATE_ASSERTION_SENTINEL");
    }

    @Test public void passes() {
        System.out.println("PRIVATE_OUTPUT_SENTINEL");
    }

    // Notify Gradle of both attempts. The first failure must remain observable.
    public static class RetryOnce extends BlockJUnit4ClassRunner {
        public RetryOnce(Class<?> type) throws InitializationError { super(type); }

        @Override protected void runChild(FrameworkMethod method, RunNotifier notifier) {
            class Result extends RunListener {
                boolean failed;
                @Override public void testFailure(Failure failure) { failed = true; }
            }
            Result result = new Result();
            notifier.addListener(result);
            try {
                super.runChild(method, notifier);
            } finally {
                notifier.removeListener(result);
            }
            if (result.failed) super.runChild(method, notifier);
        }
    }
}
