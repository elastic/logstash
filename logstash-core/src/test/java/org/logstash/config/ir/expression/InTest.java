package org.logstash.config.ir.expression;

import org.junit.Test;
import org.logstash.config.ir.DSL;
import org.logstash.config.ir.InvalidIRException;
import org.logstash.config.ir.expression.binary.In;

import static org.junit.Assert.assertEquals;

public class InTest {
    @Test
    public void rendersMembershipWithTheCollectionAsReceiver() throws InvalidIRException {
        In membership = DSL.eIn(DSL.eValue("debug"), DSL.eEventValue("[tags]"));

        assertEquals("(event.getField('[tags]').include?('debug'))", membership.toRubyString());
        assertEquals("!((event.getField('[tags]').include?('debug')))", DSL.eNot(membership).toRubyString());
        assertEquals("('debug'.include?event.getField('[tags]'))", membership.hashSource());
    }

    @Test
    public void hashesNestedMembershipWithLegacyOperandOrder() throws InvalidIRException {
        Expression nested = DSL.eAnd(DSL.eIn(DSL.eValue("debug"), DSL.eEventValue("[tags]")),
            DSL.eGt(DSL.eEventValue("[count]"), DSL.eValue(5L)));
        String legacy = "(('debug'.include?event.getField('[tags]'))&&(event.getField('[count]')>5))";
        assertEquals(legacy, nested.hashSource());
        assertEquals("org.logstash.config.ir.expression.unary.Not[" + legacy + "]", DSL.eNot(nested).hashSource());
    }

    @Test
    public void preservesTruthyFieldRenderingInsideCompositeHashes() throws InvalidIRException {
        Expression enabled = DSL.eTruthy(DSL.eEventValue("[enabled]"));
        Expression count = DSL.eGt(DSL.eEventValue("[count]"), DSL.eValue(5L));
        Expression nested = DSL.eAnd(enabled, count);
        assertEquals("((event.get('[enabled]'))&&(event.getField('[count]')>5))", nested.hashSource());
        assertEquals(nested.toRubyString(), nested.hashSource());
    }

    @Test
    public void rendersComparisonsInOperandOrder() {
        Expression count = DSL.eEventValue("[count]");
        Expression limit = DSL.eValue(5L);

        assertEquals("(event.getField('[count]')==5)", DSL.eEq(count, limit).toRubyString());
        assertEquals("(event.getField('[count]')>5)", DSL.eGt(count, limit).toRubyString());
    }
}
